import Foundation

// MARK: - Entry row click routing (pure)

/// What one mouse click on an entry row does.
///
/// Rows used `.onTapGesture(count: 2)` stacked on a single-tap gesture, so
/// SwiftUI held every single click until the double-click interval expired
/// (~0.25–0.5 s of dead time before the reader updated). Rows now run ONE
/// tap gesture that fires on every click and route it by the event's click
/// count: the first click selects at once, the second click of a
/// double-click opens the editor (the entry is already selected by then).
public enum W2BrowseRowClick: Equatable, Sendable {
    case select
    case toggleBulk
    case edit
    case none

    /// - Parameters:
    ///   - clickCount: `NSEvent.clickCount` of the click (1, 2, 3…); 0 or
    ///     unknown (keyboard/accessibility activation) counts as a single click.
    public static func action(clickCount: Int, isBulkSelecting: Bool, isTrash: Bool) -> W2BrowseRowClick {
        // In bulk mode every click toggles — rapid on/off clicks must not be
        // swallowed as a "double-click".
        if isBulkSelecting { return .toggleBulk }
        if clickCount >= 2 { return isTrash ? .none : (clickCount == 2 ? .edit : .none) }
        return .select
    }
}
