import SwiftUI
import OmegaJournalCore

// MARK: - On This Day View

struct OnThisDayView: View {
    var vm: JournalViewModel
    let onOpenEntry: (JournalEntry) -> Void
    /// Empty-state next steps: start today's entry, or browse past writing.
    var onWriteToday: (() -> Void)? = nil
    var onBrowseCalendar: (() -> Void)? = nil
    private let theme = ThemeManager.shared
    private var biometricAuth: BiometricAuth { vm.auth }

    private var thisDay: [JournalEntry] { vm.reflectiveOnThisDay }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                // Header
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 10) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(OmegaTheme.font(.title, .medium))
                            .foregroundStyle(theme.memoryColor)
                        Text("On This Day")
                            .font(OmegaTheme.titleFont)
                    }
                    Text(todayFormatted)
                        .font(OmegaTheme.font(.body))
                        .foregroundStyle(Color.secondary)
                }

                if thisDay.isEmpty {
                    emptyState
                } else {
                    // Entries from this day in past years
                    VStack(alignment: .leading, spacing: 16) {
                        Text("You wrote on this day in \(thisDay.count == 1 ? "a previous year" : "previous years"):")
                            .font(OmegaTheme.font(.bodyLarge, .medium))
                            .foregroundStyle(Color.secondary)

                        ForEach(thisDay) { entry in
                            memoryCard(entry)
                        }
                    }
                }
            }
            .padding(OmegaTheme.Spacing.xxl)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(theme.backgroundColor)
    }

    private var todayFormatted: String {
        DateFormatters.fullDate.string(from: Date())
    }

    private var emptyState: some View {
        VStack(spacing: 20) {
            ZStack {
                Circle()
                    .fill(theme.memoryColor.opacity(0.12))
                    .frame(width: OmegaTheme.scaled(90), height: OmegaTheme.scaled(90))
                Image(systemName: "calendar.badge.clock")
                    .font(OmegaTheme.font(.display, .light))
                    .foregroundStyle(theme.memoryColor.opacity(0.7))
            }
            VStack(spacing: 8) {
                Text("No memories for today yet")
                    .font(OmegaTheme.font(.heading, .medium))
                    .foregroundStyle(Color.secondary)
                Text("Keep journaling and your past entries will appear here on their anniversaries.")
                    .font(OmegaTheme.font(.body))
                    .foregroundStyle(Color.secondary.opacity(0.7))
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: OmegaTheme.scaled(360))
            }
            HStack(spacing: 10) {
                if let onWriteToday {
                    Button(action: onWriteToday) {
                        Label("Write today's entry", systemImage: "square.and.pencil")
                            .font(OmegaTheme.font(.body, .semibold))
                            .foregroundStyle(theme.onAccentColor)
                            .ojAccentCapsule(theme.accentColor, horizontal: 16, vertical: 9)
                    }
                    .ojGlassButtonStyle(prominent: true, height: 38)
                }
                if let onBrowseCalendar {
                    Button(action: onBrowseCalendar) {
                        Label("Browse the calendar", systemImage: "calendar")
                            .font(OmegaTheme.font(.body, .medium))
                            .foregroundStyle(theme.accentColor)
                            .padding(.horizontal, OmegaTheme.Spacing.ml).padding(.vertical, OmegaTheme.Spacing.ms)
                            .background(Capsule().strokeBorder(theme.accentColor.opacity(0.45), lineWidth: 1))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.top, OmegaTheme.Spacing.xxxl)
    }

    private func memoryCard(_ entry: JournalEntry) -> some View {
        let yearsAgo = OnThisDayGrouping.yearsAgo(entry.createdAt)

        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Text(entry.mood.face)
                    .font(OmegaTheme.font(.caption))
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title.isEmpty ? "Untitled" : entry.title)
                        .font(OmegaTheme.font(.heading, .semibold))
                        .foregroundStyle(Color.primary)
                    HStack(spacing: 6) {
                        Text("\(yearsAgo) \(yearsAgo == 1 ? "year" : "years") ago")
                            .font(OmegaTheme.font(.caption, .medium))
                            .foregroundStyle(theme.memoryColor)
                        Text("·")
                            .foregroundStyle(Color.secondary.opacity(0.5))
                        Text(entry.createdAt.formatted(date: .long, time: .shortened))
                            .font(OmegaTheme.metaFont)
                            .foregroundStyle(Color.secondary)
                        Text("·")
                            .foregroundStyle(Color.secondary.opacity(0.5))
                        Text(entry.readingTime)
                            .font(OmegaTheme.metaFont)
                            .foregroundStyle(Color.secondary)
                    }
                }
                Spacer()
            }

            if !entry.tags.isEmpty && !(entry.isHidden && !biometricAuth.isAuthenticated) {
                HStack(spacing: 4) {
                    ForEach(entry.tags, id: \.self) { tag in
                        Text("#\(tag)")
                            .font(OmegaTheme.font(.meta, .medium))
                            .foregroundStyle(theme.accentColor.opacity(0.85))
                            .padding(.horizontal, OmegaTheme.Spacing.s)
                            .padding(.vertical, OmegaTheme.Spacing.xs)
                            .background(theme.accentColor.opacity(0.10))
                            .clipShape(Capsule())
                    }
                }
            }

            Text(entry.isHidden && !biometricAuth.isAuthenticated ? "Hidden · unlock to read" : entry.preview)
                .font(OmegaTheme.font(.bodyLarge))
                .foregroundStyle(Color.secondary)
                .lineLimit(4)
                .lineSpacing(3)
        }
        .padding(OmegaTheme.Spacing.lg)
        .background(
            RoundedRectangle(cornerRadius: OmegaTheme.cardRadius)
                .fill(theme.cardColor.opacity(0.5))
        )
        .overlay(
            RoundedRectangle(cornerRadius: OmegaTheme.cardRadius)
                .strokeBorder(theme.memoryColor.opacity(0.2), lineWidth: 1)
        )
        .contentShape(RoundedRectangle(cornerRadius: OmegaTheme.cardRadius, style: .continuous))
        .onTapGesture { onOpenEntry(entry) }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityLabel("Open memory: \(entry.displayTitle)")
        // A tap gesture isn't something VoiceOver can press; this is.
        .accessibilityAction { onOpenEntry(entry) }
    }
}
