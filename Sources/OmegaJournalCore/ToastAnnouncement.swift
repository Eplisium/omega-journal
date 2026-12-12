import Foundation

/// VoiceOver wording for toasts. A toast is only on screen for a few seconds,
/// so it is announced when it appears; one with an Undo also says how to undo
/// from the keyboard.
public enum ToastAnnouncement {
    public static func text(message: String, actionLabel: String?, isError: Bool,
                            undoShortcut: String? = "⌘Z") -> String {
        var parts: [String] = []
        parts.append(isError ? "Error: \(message)" : message)
        if let actionLabel, !actionLabel.isEmpty {
            if let undoShortcut, actionLabel.lowercased() == "undo" {
                parts.append("\(actionLabel) available, \(spoken(undoShortcut))")
            } else {
                parts.append("\(actionLabel) available")
            }
        }
        return parts.joined(separator: ". ")
    }

    /// ⌘Z undoes the toast's action only where no text editing can own ⌘Z:
    /// no editor open in the window and no palette field.
    public static func undoShortcutActive(hasAction: Bool, isEditing: Bool, paletteOpen: Bool) -> Bool {
        hasAction && !isEditing && !paletteOpen
    }

    static func spoken(_ shortcut: String) -> String {
        shortcut.replacingOccurrences(of: "⌘", with: "Command-")
    }
}
