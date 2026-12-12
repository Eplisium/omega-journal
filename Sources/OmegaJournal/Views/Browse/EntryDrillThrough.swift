import SwiftUI

// MARK: - Entry drill-through (shared)
//
// In-context reader/editor for an entry opened from a reflective workspace
// (Calendar, Insights). Presenters cap the sheet to their workspace size — a
// sheet containing ReadView's ScrollView reports the scroll content's full
// height as its ideal size and would otherwise grow past the window on long
// entries (see CalendarView for the pattern).

/// Route wrapper so entry drill-through sheets can use `.sheet(item:)`.
struct EntryDrillThroughRoute: Identifiable {
    let entryID: String
    var id: String { entryID }
}

struct EntryDrillThroughSheet: View {
    var vm: JournalViewModel
    let entryID: String
    var contextTitle: String = "Entry"

    private let theme = ThemeManager.shared
    private var biometricAuth: BiometricAuth { vm.auth }
    @Environment(\.dismiss) private var dismiss

    /// Resolve on every body update rather than retaining an entry snapshot.
    /// The scoped lookup also removes private metadata immediately on re-lock.
    private var currentEntry: JournalEntry? {
        Self.resolveEntry(id: entryID, in: vm, isAuthenticated: biometricAuth.isAuthenticated)
    }

    static func resolveEntry(id: String, in vm: JournalViewModel, isAuthenticated: Bool) -> JournalEntry? {
        guard let entry = vm.calendarEntries.first(where: { $0.id == id }) else { return nil }
        return entry.isHidden && !isAuthenticated ? nil : entry
    }

    var body: some View {
        VStack(spacing: 0) {
            sheetHeader
            Divider().opacity(0.25)
            sheetContent
        }
        .frame(minWidth: OmegaTheme.scaled(760), minHeight: OmegaTheme.scaled(560))
        .background(theme.backgroundColor)
    }

    private var sheetHeader: some View {
        HStack(spacing: 8) {
            Label(contextTitle, systemImage: "book.closed")
                .font(OmegaTheme.font(.caption, .semibold))
                .foregroundStyle(theme.titleTextColor)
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
            .accessibilityLabel("Close \(contextTitle)")
        }
        .padding(.horizontal, OmegaTheme.Spacing.l)
        .padding(.vertical, OmegaTheme.Spacing.ms)
        .background(theme.cardColor.opacity(0.22))
    }

    @ViewBuilder
    private var sheetContent: some View {
        if let entry = currentEntry {
            if vm.editingEntryId == entryID {
                EditorView(vm: vm, entry: entry)
                    .id("drill-editor-\(entry.id)")
            } else {
                ReadView(vm: vm, entry: entry)
                    .id("drill-reader-\(entry.id)")
            }
        } else {
            VStack(spacing: 12) {
                Image(systemName: "lock.fill")
                    .font(OmegaTheme.font(.title, .light))
                    .foregroundStyle(theme.accentColor)
                Text("Entry unavailable")
                    .font(OmegaTheme.font(.heading, .semibold, design: .serif))
                    .foregroundStyle(theme.titleTextColor)
                Text("This entry is no longer available in the current scope.")
                    .font(OmegaTheme.font(.caption))
                    .foregroundStyle(theme.secondaryTextColor)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: OmegaTheme.scaled(310))
                Button("Close", action: { dismiss() })
                    .buttonStyle(.bordered)
                    .tint(theme.accentColor)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(OmegaTheme.Spacing.xxl)
        }
    }
}
