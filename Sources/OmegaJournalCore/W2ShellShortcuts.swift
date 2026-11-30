import Foundation

// MARK: - Menu keyboard shortcuts (single source of truth)
//
// Every menu-bar shortcut the app binds lives in `W2ShellShortcutMap.menu`.
// The App's `Commands` read it, the shortcut help reads it, and the tests
// check it against Apple's standard macOS shortcuts (HIG "Keyboards" table)
// and against itself, so a new binding can't silently shadow ⌃⌘F (Enter Full
// Screen), ⌘E (Use Selection for Find) or ⇧⌘S (Save As / Duplicate) again.

/// A key plus modifiers, independent of SwiftUI so the map is unit-testable.
public struct W2ShellShortcut: Hashable, Sendable, CustomStringConvertible {
    public enum Key: Hashable, Sendable {
        case character(Character)
        case returnKey
        case escape
        case delete
        case tab
        case space
        case upArrow, downArrow, leftArrow, rightArrow
    }

    public var key: Key
    public var command: Bool
    public var shift: Bool
    public var option: Bool
    public var control: Bool

    public init(_ key: Key, command: Bool = true, shift: Bool = false, option: Bool = false, control: Bool = false) {
        self.key = key
        self.command = command
        self.shift = shift
        self.option = option
        self.control = control
    }

    public static func cmd(_ c: Character) -> W2ShellShortcut { .init(.character(c)) }
    public static func shiftCmd(_ c: Character) -> W2ShellShortcut { .init(.character(c), shift: true) }
    public static func optCmd(_ c: Character) -> W2ShellShortcut { .init(.character(c), option: true) }
    public static func ctrlCmd(_ c: Character) -> W2ShellShortcut { .init(.character(c), control: true) }

    /// Mac-style label in the HIG modifier order (⌃ ⌥ ⇧ ⌘), e.g. "⇧⌘↩".
    public var display: String {
        var s = ""
        if control { s += "⌃" }
        if option { s += "⌥" }
        if shift { s += "⇧" }
        if command { s += "⌘" }
        switch key {
        case .character(let c): s += String(c).uppercased()
        case .returnKey: s += "↩"
        case .escape: s += "⎋"
        case .delete: s += "⌫"
        case .tab: s += "⇥"
        case .space: s += "Space"
        case .upArrow: s += "↑"
        case .downArrow: s += "↓"
        case .leftArrow: s += "←"
        case .rightArrow: s += "→"
        }
        return s
    }

    public var description: String { display }

    /// Case-insensitive identity: ⌘e and ⌘E are the same key equivalent.
    public static func == (a: W2ShellShortcut, b: W2ShellShortcut) -> Bool {
        a.normalizedKey == b.normalizedKey && a.command == b.command && a.shift == b.shift
            && a.option == b.option && a.control == b.control
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(normalizedKey)
        hasher.combine(command); hasher.combine(shift); hasher.combine(option); hasher.combine(control)
    }

    private var normalizedKey: Key {
        if case .character(let c) = key { return .character(Character(String(c).lowercased())) }
        return key
    }
}

/// Every command the menu bar offers. Raw values are stable identifiers.
public enum W2ShellMenuCommandID: String, CaseIterable, Sendable {
    // File
    case newEntry, newFromTemplate, newFromPrompt, openInNewWindow, importEntries
    // Edit
    case find, searchAllEntries
    // Entry
    case editEntry, togglePin, toggleFavorite, toggleArchive, duplicate, exportEntry
    case askJournal, suggestTitleAndTags, goDeeper, nextEntry, previousEntry
    // View
    case commandPalette, zenMode, showToday, showJournal, showCalendar, showInsights, lockHiddenEntries
    // Format
    case formatBold, formatItalic, formatStrikethrough, formatCode
    case formatHeading1, formatHeading2, formatHeading3
    case formatBulletList, formatNumberedList, formatChecklist, formatToggleTask, formatQuote
    case formatLink, formatCodeBlock, formatDivider
}

public enum W2ShellShortcutMap {
    /// The app's menu shortcuts. Commands without an entry have no shortcut.
    ///
    /// Wave-2 remaps (old → new), all checked against `systemReserved`:
    /// - Edit Entry ⌘E → ⌘↩ (⌘E is "Use Selection for Find"). The item is
    ///   disabled while editing, so ⌘↩ still reaches the body editor as Done.
    /// - Zen Mode ⌃⌘F → ⇧⌘↩ (⌃⌘F is View ▸ Enter Full Screen).
    /// - Favorite ⇧⌘S → ⌃⌘L (⇧⌘S is Save As / Duplicate).
    /// - Pin ⇧⌘P → ⌃⌘P (⇧⌘P is Page Setup).
    /// - Duplicate ⌃⌘D → ⌘D (⌃⌘D is Look Up in Dictionary).
    /// - Ask Your Journal ⇧⌘A → ⌥⌘A (⇧⌘A is Deselect All).
    public static let menu: [W2ShellMenuCommandID: W2ShellShortcut] = [
        .newEntry: .cmd("n"),
        .newFromTemplate: .shiftCmd("n"),
        .newFromPrompt: .optCmd("n"),
        .openInNewWindow: .optCmd("o"),
        .importEntries: .shiftCmd("i"),

        .find: .cmd("f"),
        .searchAllEntries: .optCmd("f"),

        .editEntry: .init(.returnKey),
        .togglePin: .ctrlCmd("p"),
        .toggleFavorite: .ctrlCmd("l"),
        .toggleArchive: .ctrlCmd("a"),
        .duplicate: .cmd("d"),
        .exportEntry: .ctrlCmd("e"),
        .askJournal: .optCmd("a"),
        .nextEntry: .cmd("]"),
        .previousEntry: .cmd("["),

        .commandPalette: .cmd("k"),
        .zenMode: .init(.returnKey, shift: true),
        .showToday: .cmd("1"),
        .showJournal: .cmd("2"),
        .showCalendar: .cmd("3"),
        .showInsights: .cmd("4"),
        .lockHiddenEntries: .cmd("l"),

        .formatBold: .cmd("b"),
        .formatItalic: .cmd("i"),
        .formatStrikethrough: .shiftCmd("x"),
        .formatCode: .shiftCmd("e"),
        .formatHeading1: .ctrlCmd("1"),
        .formatHeading2: .ctrlCmd("2"),
        .formatHeading3: .ctrlCmd("3"),
        .formatBulletList: .shiftCmd("8"),
        .formatNumberedList: .shiftCmd("7"),
        .formatChecklist: .shiftCmd("l"),
        .formatToggleTask: .shiftCmd("d"),
        .formatQuote: .shiftCmd("'"),
        .formatLink: .shiftCmd("k"),
        .formatCodeBlock: .shiftCmd("j"),
        .formatDivider: .shiftCmd("-"),
    ]

    public static func shortcut(for id: W2ShellMenuCommandID) -> W2ShellShortcut? { menu[id] }

    /// "⌘↩"-style label for a command, or "" when it has none.
    public static func display(for id: W2ShellMenuCommandID) -> String { menu[id]?.display ?? "" }

    /// Shortcuts bound outside the menu bar (views and the global hotkey).
    /// They share the key space with the menu, so they are checked too.
    /// ⌘↩ is deliberately absent: it is the editor's Done, the palette's
    /// secondary action and Quick Capture's Save, and the menu's Edit Entry
    /// is disabled wherever those apply.
    public static let inView: [String: W2ShellShortcut] = [
        "reader.print": .cmd("p"),
        "editor.largerText": .cmd("="),
        "editor.smallerText": .cmd("-"),
        "editor.findReplace": .init(.character("f"), shift: true, option: true),
        "global.newEntryHotkey": .optCmd("j"),
    ]

    /// Apple's standard macOS shortcuts — every ⌘ combination in the HIG
    /// "Keyboards" table — plus ones the system or SwiftUI binds in every app:
    /// Show Sidebar (⌃⌘S, added for NavigationSplitView), Lock Screen (⌃⌘Q),
    /// Save As (⌥⌘S on some apps), Space/Tab app switching.
    ///
    /// Deliberately NOT listed, because Omega uses them for the standard
    /// meaning: ⌘B bold, ⌘I italic, ⌘F find, ⌥⌘F search field, ⌘N new,
    /// ⌘P print, ⌘- smaller text. ⌘[ / ⌘] (HIG: left/right align) are
    /// Previous/Next entry, the browser/Finder back-forward convention; Omega
    /// has no text alignment commands.
    public static let systemReserved: Set<W2ShellShortcut> = {
        let command: [Character] = ["a", "c", "e", "g", "h", "j", "m", "o", "q", "s", "t", "u", "v", "w", "x", "z",
                                    ",", ".", "|", "?", ";", ":", "`", " "]
        let shiftCommand: [Character] = ["3", "4", "a", "c", "g", "p", "q", "s", "v", "w", "z", "=", "`", " "]
        let optionCommand: [Character] = ["8", "c", "d", "=", "/", "`", "h", "-", "i", "m", " ", "t", "v", "w", "s"]
        let controlCommand: [Character] = ["c", "d", "f", " ", "v", "q", "s"]
        var set = Set<W2ShellShortcut>()
        command.forEach { set.insert(.cmd($0)) }
        shiftCommand.forEach { set.insert(.shiftCmd($0)) }
        optionCommand.forEach { set.insert(.optCmd($0)) }
        controlCommand.forEach { set.insert(.ctrlCmd($0)) }
        set.insert(.init(.character("q"), shift: true, option: true))
        set.insert(.init(.character("v"), shift: true, option: true))
        set.insert(.init(.escape, option: true))
        set.insert(.init(.tab))
        set.insert(.init(.tab, shift: true))
        return set
    }()

    /// Pairs of commands (or a command and a reserved shortcut) that share a
    /// key equivalent. Empty when the map is clean.
    public static func conflicts() -> [String] {
        var out: [String] = []
        var seen: [W2ShellShortcut: String] = [:]
        let all = menu.map { ($0.key.rawValue, $0.value) } + inView.map { ($0.key, $0.value) }
        for (name, shortcut) in all.sorted(by: { $0.0 < $1.0 }) {
            if let other = seen[shortcut] { out.append("\(shortcut.display): \(other) and \(name)") }
            seen[shortcut] = name
            if systemReserved.contains(shortcut) { out.append("\(shortcut.display): \(name) shadows a standard macOS shortcut") }
        }
        return out
    }
}

/// The Settings ▸ About shortcut list, built from the map so it can't drift.
public enum W2ShellShortcutHelp {
    public static var rows: [(keys: String, label: String)] {
        let d = W2ShellShortcutMap.display(for:)
        return [
            (d(.newEntry), "New entry"),
            (d(.newFromTemplate), "New from template"),
            (d(.newFromPrompt), "New from today's prompt"),
            (d(.openInNewWindow), "Open entry in new window"),
            (d(.commandPalette), "Command palette"),
            (d(.find), "Find (in entry or list)"),
            (d(.searchAllEntries), "Search all entries"),
            ("⌘,", "Settings"),
            ("\(d(.previousEntry)) / \(d(.nextEntry))", "Previous / next entry"),
            (d(.editEntry), "Edit entry · finish editing"),
            (d(.zenMode), "Zen mode"),
            (d(.togglePin), "Pin / unpin"),
            (d(.toggleFavorite), "Favorite / unfavorite"),
            (d(.toggleArchive), "Archive entry"),
            (d(.duplicate), "Duplicate entry"),
            (d(.exportEntry), "Export entry"),
            (d(.askJournal), "Ask your journal"),
            ("⌘Z / ⇧⌘Z", "Undo / redo trash, archive, hide, pin…"),
            (d(.lockHiddenEntries), "Lock hidden entries"),
            ("\(d(.formatBold)) / \(d(.formatItalic))", "Bold / Italic"),
            ("\(d(.showToday))…\(d(.showInsights))", "Today / Journal / Calendar / Insights"),
            ("⎋", "Close editor or palette"),
        ]
    }
}
