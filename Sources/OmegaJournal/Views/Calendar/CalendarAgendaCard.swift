import SwiftUI
import OmegaJournalCore

// MARK: - Calendar agenda and day inspector
//
// Own structs (not CalendarView builders), so a change that only touches the
// agenda or the inspector doesn't re-run the whole calendar body.

/// Agenda lists writing days only; an empty selected day is described
/// once, by the inspector, instead of again inside the agenda.
struct CalendarAgendaCard: View {
    let snapshot: CalendarMonthSnapshot
    let monthTitle: String
    let selectedDay: Date
    let calendar: Calendar
    let onSelectDay: (Date) -> Void
    let onOpen: (JournalEntry) -> Void
    private let theme = ThemeManager.shared

    var body: some View {
        let days = snapshot.writingDays
        return VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Agenda")
                        .font(OmegaTheme.font(.bodyLarge, .semibold))
                        .foregroundStyle(theme.titleTextColor)
                    Text("Writing days in \(monthTitle).")
                        .font(OmegaTheme.font(.meta))
                        .foregroundStyle(theme.secondaryTextColor)
                }
                Spacer()
                Text("\(days.count) \(days.count == 1 ? "day" : "days")")
                    .font(OmegaTheme.font(.meta, .medium))
                    .foregroundStyle(theme.secondaryTextColor)
            }

            if days.isEmpty {
                agendaEmptyState
            } else {
                LazyVStack(alignment: .leading, spacing: 14) {
                    ForEach(days, id: \.self) { day in
                        agendaDaySection(day, entries: snapshot.entries(on: day, calendar: calendar))
                    }
                }
            }
        }
        .padding(OmegaTheme.Spacing.lg)
        .ojPanel(fill: 0.45)
    }

    private var agendaEmptyState: some View {
        VStack(spacing: 8) {
            Image(systemName: "calendar.badge.exclamationmark")
                .font(OmegaTheme.font(.title, .light))
                .foregroundStyle(theme.secondaryTextColor)
            Text("No writing days in \(monthTitle).")
                .font(OmegaTheme.font(.caption, .medium))
                .foregroundStyle(theme.titleTextColor)
            Text("Pick a day and use New Entry in the inspector to start one.")
                .font(OmegaTheme.font(.meta))
                .foregroundStyle(theme.secondaryTextColor)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, OmegaTheme.Spacing.xxl)
    }

    private func agendaDaySection(_ day: Date, entries: [JournalEntry]) -> some View {
        let isSelected = calendar.isDate(day, inSameDayAs: selectedDay)

        return VStack(alignment: .leading, spacing: 8) {
            Button(action: { onSelectDay(day) }) {
                HStack(spacing: 10) {
                    VStack(alignment: .leading, spacing: 1) {
                        Text(day.formatted(.dateTime.weekday(.wide)))
                            .font(OmegaTheme.font(.meta, .semibold))
                            .foregroundStyle(theme.secondaryTextColor)
                        Text(day.formatted(.dateTime.month(.abbreviated).day().year()))
                            .font(OmegaTheme.font(.bodyLarge, .semibold))
                            .foregroundStyle(theme.titleTextColor)
                    }
                    Spacer()
                    Text("\(entries.count) \(entryWord(for: entries.count))")
                        .font(OmegaTheme.font(.meta, .medium))
                        .foregroundStyle(isSelected ? theme.accentColor : theme.secondaryTextColor)
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "chevron.right")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundStyle(isSelected ? theme.accentColor : theme.secondaryTextColor)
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
                CalendarEntryRow(entry: entry, onOpen: { onOpen(entry) })
            }
        }
    }

    private func entryWord(for count: Int) -> String {
        count == 1 ? "entry" : "entries"
    }
}

/// The selected day: heading, New Entry, one metrics line and its entries.
struct CalendarDayInspector: View {
    let snapshot: CalendarMonthSnapshot
    let selectedDay: Date
    let calendar: Calendar
    var fillsHeight: Bool = false
    let onCreate: () -> Void
    let onOpen: (JournalEntry) -> Void
    private let theme = ThemeManager.shared

    var body: some View {
        let entries = snapshot.entries(on: selectedDay, calendar: calendar)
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
                    OmegaEyebrow(verbatim: heading.caption, tracking: 0.8)
                    Text(heading.title)
                        .font(OmegaTheme.font(.heading, .bold, design: .serif))
                        .foregroundStyle(theme.titleTextColor)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .accessibilityLabel(dateTitle)
                        .accessibilityAddTraits(.isHeader)
                }

                Spacer(minLength: 8)

                Button(action: onCreate) {
                    Label("New Entry", systemImage: "square.and.pencil")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundStyle(theme.onAccentColor)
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
                        .foregroundStyle(theme.secondaryTextColor)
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
                    .foregroundStyle(theme.secondaryTextColor)
                    .padding(.vertical, OmegaTheme.Spacing.xxs)
            } else {
                VStack(spacing: 7) {
                    ForEach(entries) { entry in
                        CalendarEntryRow(entry: entry, onOpen: { onOpen(entry) })
                    }
                }
            }
            if fillsHeight { Spacer(minLength: 0) }
        }
        .padding(OmegaTheme.Spacing.lg)
        .frame(maxWidth: .infinity, maxHeight: fillsHeight ? .infinity : nil, alignment: .topLeading)
        .ojPanel(fill: 0.56)
        .accessibilityElement(children: .contain)
    }
}
