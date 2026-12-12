import SwiftUI
import OmegaJournalCore

// MARK: - Insights building blocks
//
// Section card, pattern row, entry rows, the day sheet and the scope bar.
// Each chart lives in its own file under Charts/.

struct InsightSection<Content: View>: View {
    let title: CopyText
    let subtitle: CopyText
    let content: Content

    /// Literal copy (localisable).
    init(title: CopyText, subtitle: CopyText, @ViewBuilder content: () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.content = content()
    }

    /// Runtime strings, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(title: S, subtitle: String, @ViewBuilder content: () -> Content) {
        self.init(title: .verbatim(String(title)), subtitle: .verbatim(subtitle), content: content)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            OmegaSectionHeader(title: title, subtitle: subtitle, style: .serif)
            content
        }
        .padding(OmegaTheme.Spacing.lg)
        .frame(maxWidth: .infinity, alignment: .leading)
        .ojPanel(fill: 0.44)
    }
}

struct PatternRow: View {
    let icon: String
    let title: CopyText
    /// Data (a weekday, an hour, a streak): always verbatim.
    let value: String
    let tint: Color
    private let theme = ThemeManager.shared

    /// Literal title (localisable).
    init(icon: String, title: CopyText, value: String, tint: Color) {
        self.icon = icon
        self.title = title
        self.value = value
        self.tint = tint
    }

    /// Runtime title, rendered verbatim.
    @_disfavoredOverload
    init<S: StringProtocol>(icon: String, title: S, value: String, tint: Color) {
        self.init(icon: icon, title: .verbatim(String(title)), value: value, tint: tint)
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundStyle(tint)
                .frame(width: OmegaTheme.scaled(27), height: OmegaTheme.scaled(27))
                .background(RoundedRectangle(cornerRadius: OmegaTheme.Radius.control, style: .continuous).fill(tint.opacity(0.13)))
            VStack(alignment: .leading, spacing: 1) {
                title.text
                    .font(OmegaTheme.font(.meta))
                    .foregroundStyle(theme.secondaryTextColor)
                Text(value)
                    .font(OmegaTheme.font(.caption, .semibold))
                    .foregroundStyle(theme.bodyTextColor)
                    .lineLimit(1)
            }
            Spacer()
        }
        .padding(.vertical, OmegaTheme.Spacing.xs)
        .accessibilityElement(children: .combine)
    }
}

/// A compact, clickable row for the recent-writing section.
struct InsightsEntryRow: View {
    let entry: JournalEntry
    let onOpen: () -> Void
    private let theme = ThemeManager.shared
    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 10) {
                Text(entry.mood.face)
                    .font(OmegaTheme.font(.bodyLarge))
                    .frame(width: OmegaTheme.scaled(22))

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        if entry.isHidden {
                            Image(systemName: "lock.open")
                                .font(OmegaTheme.font(.meta, .semibold))
                                .foregroundStyle(theme.accentColor)
                                .accessibilityHidden(true)
                        }
                        Text(entry.displayTitle)
                            .font(OmegaTheme.font(.caption, .semibold))
                            .foregroundStyle(theme.titleTextColor)
                            .lineLimit(1)
                    }
                    Text("\(entry.createdAt.formatted(.dateTime.month(.abbreviated).day())) · \(entry.wordCount) words")
                        .font(OmegaTheme.font(.meta))
                        .foregroundStyle(theme.secondaryTextColor)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Image(systemName: "chevron.right")
                    .font(OmegaTheme.font(.meta, .semibold))
                    .foregroundStyle(theme.secondaryTextColor.opacity(isHovered ? 0.9 : 0.45))
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, OmegaTheme.Spacing.m)
            .padding(.vertical, OmegaTheme.Spacing.s)
            .background(
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous)
                    .fill(theme.cardColor.opacity(isHovered ? 0.62 : 0.4))
            )
            .overlay(
                RoundedRectangle(cornerRadius: OmegaTheme.Radius.row, style: .continuous)
                    .strokeBorder(theme.accentColor.opacity(isHovered ? 0.35 : 0), lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .accessibilityElement(children: .combine)
        .accessibilityHint("Open this entry in Insights")
    }
}

/// Lists every entry behind a multi-entry day; each row opens the full sheet.
struct DayEntriesSheet: View {
    let day: Date
    let entries: [JournalEntry]
    let onOpen: (JournalEntry) -> Void

    private let theme = ThemeManager.shared
    @Environment(\.dismiss) private var dismiss

    private static let dayFormatter = DateFormatters.fullDate

    private var sortedEntries: [JournalEntry] {
        entries.sorted { $0.createdAt < $1.createdAt }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(Self.dayFormatter.string(from: day))
                        .font(OmegaTheme.font(.bodyLarge, .semibold, design: .serif))
                        .foregroundStyle(theme.titleTextColor)
                    Text("\(entries.count) \(Plural.word(entries.count, "entry", "entries")) written this day")
                        .font(OmegaTheme.font(.meta))
                        .foregroundStyle(theme.secondaryTextColor)
                }
                Spacer()
                Button(action: { dismiss() }) {
                    Label("Close", systemImage: "xmark")
                        .font(OmegaTheme.font(.meta, .semibold))
                        .foregroundStyle(theme.accentColor)
                        .padding(.horizontal, OmegaTheme.Spacing.ms)
                        .padding(.vertical, OmegaTheme.Spacing.sm)
                        .background(Capsule().fill(theme.accentColor.opacity(0.14)))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close day entries")
            }
            .padding(.horizontal, OmegaTheme.Spacing.l)
            .padding(.vertical, OmegaTheme.Spacing.m)
            .background(theme.cardColor.opacity(0.22))

            Divider().opacity(0.25)

            ScrollView {
                VStack(spacing: 8) {
                    ForEach(sortedEntries, id: \.id) { entry in
                        CalendarEntryRow(entry: entry, onOpen: { onOpen(entry) })
                    }
                }
                .padding(OmegaTheme.Spacing.l)
            }
        }
        .background(theme.backgroundColor)
    }
}

/// Literal message (localisable).
func chartEmptyState(_ message: CopyText, icon: String) -> some View {
    HStack {
        Spacer()
        VStack(spacing: 8) {
            Image(systemName: icon)
                .font(OmegaTheme.font(.title, .light))
                .foregroundStyle(Color.secondary.opacity(0.55))
            message.text
                .font(OmegaTheme.font(.caption))
                .foregroundStyle(Color.secondary)
        }
        .padding(.vertical, OmegaTheme.Spacing.xxl)
        Spacer()
    }
}

/// Runtime message, rendered verbatim.
@_disfavoredOverload
func chartEmptyState<S: StringProtocol>(_ message: S, icon: String) -> some View {
    chartEmptyState(.verbatim(String(message)), icon: icon)
}
