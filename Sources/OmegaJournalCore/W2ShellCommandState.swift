import Foundation

// MARK: - Per-window menu command state (pure)
//
// The journal window publishes one of these through `focusedSceneValue`, so
// the menu bar shows the key window's state: "Pin" vs "Unpin", disabled items
// when nothing applies, and — because each window publishes its own — a menu
// command acts on exactly one window (it used to be a NotificationCenter
// broadcast that every window obeyed: Pin toggled twice with two windows).

public struct W2ShellEntryCommandState: Equatable, Sendable {
    /// An entry is selected (in a journal window) or shown (in an entry window).
    public var hasEntry: Bool
    public var isTrashed: Bool
    public var isPinned: Bool
    public var isFavorite: Bool
    public var isArchived: Bool
    /// A hidden entry whose content is masked right now.
    public var isLockedHidden: Bool
    public var isEditing: Bool
    public var isZenMode: Bool
    public var isPaletteOpen: Bool
    /// The window shows the entry list (Journal workspace), so Next/Previous
    /// and Find-in-list apply.
    public var showsEntryList: Bool
    /// One-entry window opened with "Open in New Window".
    public var isEntryWindow: Bool
    /// On-device writing help can run (Ask, Suggest, Go deeper).
    public var assistAvailable: Bool

    public init(hasEntry: Bool = false, isTrashed: Bool = false, isPinned: Bool = false, isFavorite: Bool = false,
                isArchived: Bool = false, isLockedHidden: Bool = false, isEditing: Bool = false, isZenMode: Bool = false,
                isPaletteOpen: Bool = false, showsEntryList: Bool = false, isEntryWindow: Bool = false,
                assistAvailable: Bool = false) {
        self.hasEntry = hasEntry; self.isTrashed = isTrashed; self.isPinned = isPinned; self.isFavorite = isFavorite
        self.isArchived = isArchived; self.isLockedHidden = isLockedHidden; self.isEditing = isEditing
        self.isZenMode = isZenMode; self.isPaletteOpen = isPaletteOpen; self.showsEntryList = showsEntryList
        self.isEntryWindow = isEntryWindow; self.assistAvailable = assistAvailable
    }

    /// No window focused (Settings, the Quick Capture popover, no window).
    public static let none = W2ShellEntryCommandState()

    private var actionableEntry: Bool { hasEntry && !isTrashed }

    public func title(for id: W2ShellMenuCommandID) -> String {
        switch id {
        case .newEntry: "New Entry"
        case .newFromTemplate: "New from Template…"
        case .newFromPrompt: "New from Today's Prompt"
        case .openInNewWindow: "Open in New Window"
        case .importEntries: "Import Entries…"
        case .find: "Find"
        case .searchAllEntries: "Search All Entries"
        case .editEntry: "Edit Entry"
        case .togglePin: isPinned ? "Unpin" : "Pin"
        case .toggleFavorite: isFavorite ? "Unfavorite" : "Favorite"
        case .toggleArchive: isArchived ? "Unarchive" : "Archive"
        case .duplicate: "Duplicate"
        case .exportEntry: "Export Entry…"
        case .askJournal: "Ask Your Journal…"
        case .suggestTitleAndTags: "Suggest Title & Tags…"
        case .goDeeper: "Go Deeper…"
        case .nextEntry: "Next Entry"
        case .previousEntry: "Previous Entry"
        case .commandPalette: isPaletteOpen ? "Close Command Palette" : "Command Palette"
        case .zenMode: isZenMode ? "Exit Zen Mode" : "Zen Mode"
        case .showToday: "Today"
        case .showJournal: "Journal"
        case .showCalendar: "Calendar"
        case .showInsights: "Insights"
        case .lockHiddenEntries: "Lock Hidden Entries"
        case .formatBold: "Bold"
        case .formatItalic: "Italic"
        case .formatStrikethrough: "Strikethrough"
        case .formatCode: "Inline Code"
        case .formatHeading1: "Heading 1"
        case .formatHeading2: "Heading 2"
        case .formatHeading3: "Heading 3"
        case .formatBulletList: "Bullet List"
        case .formatNumberedList: "Numbered List"
        case .formatChecklist: "Checklist"
        case .formatToggleTask: "Toggle Task Done"
        case .formatQuote: "Quote"
        case .formatLink: "Link"
        case .formatCodeBlock: "Code Block"
        case .formatDivider: "Divider"
        }
    }

    /// Whether the command can run in this window right now. App-wide
    /// commands (New Entry, Today, Lock…) are decided by `isAppWide` instead.
    public func isEnabled(_ id: W2ShellMenuCommandID) -> Bool {
        switch id {
        case .newEntry, .newFromTemplate, .newFromPrompt, .importEntries,
             .showToday, .showJournal, .showCalendar, .showInsights, .lockHiddenEntries:
            return !isEntryWindow || id == .newEntry || id == .lockHiddenEntries
        case .commandPalette:
            return !isEntryWindow && !isZenMode
        case .find:
            return true
        case .searchAllEntries:
            return !isEntryWindow
        case .openInNewWindow:
            return actionableEntry && !isEntryWindow && !isPaletteOpen
        case .editEntry:
            // Disabled while editing so ⌘↩ reaches the body editor as Done,
            // and while the palette is open (its ⌘↩ opens the highlighted row).
            return actionableEntry && !isEditing && !isPaletteOpen
        case .togglePin, .toggleFavorite, .toggleArchive, .duplicate:
            return actionableEntry && !isPaletteOpen
        case .exportEntry:
            return hasEntry && !isPaletteOpen
        case .askJournal:
            return assistAvailable && !isEntryWindow && !isPaletteOpen
        case .suggestTitleAndTags, .goDeeper:
            return assistAvailable && isEditing && !isLockedHidden
        case .nextEntry, .previousEntry:
            return showsEntryList && !isEditing && !isPaletteOpen && !isEntryWindow
        case .zenMode:
            return isEditing
        case .formatBold, .formatItalic, .formatStrikethrough, .formatCode,
             .formatHeading1, .formatHeading2, .formatHeading3,
             .formatBulletList, .formatNumberedList, .formatChecklist, .formatToggleTask, .formatQuote,
             .formatLink, .formatCodeBlock, .formatDivider:
            // The Format menu only applies to an open editor.
            return isEditing && !isPaletteOpen
        }
    }

    /// Commands that still make sense with no journal window focused (the
    /// Settings window or Quick Capture popover is key): they go to the most
    /// recently used journal window.
    public static func isAppWide(_ id: W2ShellMenuCommandID) -> Bool {
        switch id {
        case .newEntry, .newFromTemplate, .newFromPrompt, .importEntries,
             .showToday, .showJournal, .showCalendar, .showInsights, .lockHiddenEntries:
            true
        default:
            false
        }
    }
}

// MARK: - Window title (pure)

/// What a journal window calls itself in the title bar, the Window menu and
/// Mission Control. A locked hidden entry is "Hidden entry"; while App Lock is
/// on, no entry title is exposed at all.
public struct W2ShellWindowTitle: Equatable, Sendable {
    public var title: String
    public var subtitle: String

    public init(title: String, subtitle: String) {
        self.title = title
        self.subtitle = subtitle
    }

    public static let appName = "Omega Journal"
    public static let hiddenEntryTitle = "Hidden entry"

    /// - Parameters:
    ///   - section: the sidebar destination's title ("All Entries", "Today"…).
    ///   - entryTitle: the shown entry's title, nil when no entry is shown.
    ///   - entryIsHidden / hiddenLocked: masks a hidden entry's title.
    ///   - appLocked: App Lock is covering the window.
    public static func compute(section: String?, entryTitle: String?, entryIsHidden: Bool,
                               hiddenLocked: Bool, isEditing: Bool, appLocked: Bool) -> W2ShellWindowTitle {
        if appLocked { return W2ShellWindowTitle(title: appName, subtitle: "Locked") }
        let sectionTitle = (section?.isEmpty == false) ? section! : appName
        guard let entryTitle else { return W2ShellWindowTitle(title: sectionTitle, subtitle: "") }
        let shown: String
        if entryIsHidden && hiddenLocked {
            shown = hiddenEntryTitle
        } else {
            let trimmed = entryTitle.trimmingCharacters(in: .whitespacesAndNewlines)
            shown = trimmed.isEmpty ? "Untitled" : trimmed
        }
        let subtitle = isEditing ? "Editing · \(sectionTitle)" : sectionTitle
        return W2ShellWindowTitle(title: shown, subtitle: subtitle)
    }
}
