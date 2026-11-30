import Foundation

/// Which entries Ask your journal reads. The lists on screen are scoped to
/// the selected notebook; the panel says so and lets the user widen it
/// instead of silently answering from one notebook only.
enum W2EditAskScope: String, CaseIterable, Sendable {
    case thisNotebook, allNotebooks

    static let storageKey = "askJournal.scope"

    /// The panel's privacy line, matching the one hidden-entry rule.
    static func privacyLine(includesHidden: Bool) -> String {
        includesHidden
            ? "Runs on this Mac. Hidden entries are included only while unlocked."
            : "Runs on this Mac. Hidden entries are never included."
    }
}
