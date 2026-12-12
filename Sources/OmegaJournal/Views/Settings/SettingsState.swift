import SwiftUI
import OmegaJournalCore

// MARK: - Serial backup work

/// One backup operation at a time: a second request while one is running is
/// refused (the buttons are disabled meanwhile), so backup, verify, restore
/// and the integrity check can never interleave.
@MainActor
@Observable
final class BackupWork {
    enum Kind: Equatable, Sendable { case backup, integrity, verify, restore }

    private(set) var running: Kind?
    var isBusy: Bool { running != nil }

    /// Runs `work` unless another operation is in flight; nil when refused.
    func run<T>(_ kind: Kind, _ work: () async -> T) async -> T? {
        guard running == nil else { return nil }
        running = kind
        defer { running = nil }
        return await work()
    }
}

// MARK: - Custom theme colours

/// The four custom-theme pickers in Settings. Seeded from the live theme and
/// re-seeded whenever the theme changes elsewhere (e.g. the command palette),
/// so the pickers never show stale colours.
struct CustomThemeColors: Equatable {
    var accent: Color
    var background: Color
    var sidebar: Color
    var card: Color

    init(accent: Color, background: Color, sidebar: Color, card: Color) {
        self.accent = accent
        self.background = background
        self.sidebar = sidebar
        self.card = card
    }

    init(theme: ThemeManager) {
        self.init(accent: theme.accentColor, background: theme.backgroundColor,
                  sidebar: theme.sidebarColor, card: theme.cardColor)
    }

    /// Identity of the live theme colours, for `onChange`.
    static func liveKey(_ theme: ThemeManager) -> CustomThemeColors { CustomThemeColors(theme: theme) }
}
