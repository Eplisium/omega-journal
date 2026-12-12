import SwiftUI
import OmegaJournalCore

// MARK: - Toast host
//
// `vm.toast` used to be drawn only by DetailView, which exists only in the
// Journal workspace. On Today, Calendar, Insights and On This Day, export and
// import results, errors, Undo and "Hidden entries locked" never appeared, and
// Settings toasted into the pane its own sheet was covering. Now the window
// hosts the toast once (ContentView), and a sheet that covers the window
// (Settings, the tag manager) hosts it as well. `ToastHostStack` lets only the
// frontmost of a window's hosts draw, so a toast never shows twice.

/// Which of a window's toast hosts draws `vm.toast`: the one shown last. Keyed
/// by view model, so each window (each has its own model) is independent.
@MainActor
@Observable
final class ToastHostStack {
    static let shared = ToastHostStack()

    private var hosts: [ObjectIdentifier: [UUID]] = [:]

    func push(_ host: UUID, owner: ObjectIdentifier) {
        var list = hosts[owner, default: []]
        list.removeAll { $0 == host }
        list.append(host)
        hosts[owner] = list
    }

    func remove(_ host: UUID, owner: ObjectIdentifier) {
        guard var list = hosts[owner] else { return }
        list.removeAll { $0 == host }
        hosts[owner] = list.isEmpty ? nil : list
    }

    func isFrontmost(_ host: UUID, owner: ObjectIdentifier) -> Bool {
        hosts[owner]?.last == host
    }
}

/// Draws the view model's toast at the top of the view it modifies, while it
/// is the frontmost host for that view model.
struct WindowToastHost: ViewModifier {
    var vm: JournalViewModel
    @State private var hostID = UUID()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let stack = ToastHostStack.shared

    func body(content: Content) -> some View {
        let owner = ObjectIdentifier(vm)
        content
            .overlay(alignment: .top) {
                // The animation is scoped to the toast layer; on the whole
                // window it would also animate whatever changed alongside it.
                ZStack(alignment: .top) {
                    if stack.isFrontmost(hostID, owner: owner), let toast = vm.toast {
                        ToastView(toast: toast,
                                  undoShortcutActive: W2ShellToastAnnouncement.undoShortcutActive(
                                      hasAction: toast.actionLabel != nil, isEditing: vm.isEditing,
                                      paletteOpen: vm.showCommandPalette)) { Self.handleAction(toast, vm: vm) }
                            .padding(.top, 14)
                            .transition(.move(edge: .top).combined(with: .opacity))
                    }
                }
                .animation(reduceMotion ? nil : .spring(response: 0.35, dampingFraction: 0.8), value: vm.toast)
            }
            .onAppear { stack.push(hostID, owner: owner) }
            .onDisappear { stack.remove(hostID, owner: owner) }
            // A toast is on screen for seconds: VoiceOver reads it as it
            // appears (once — only the frontmost host announces).
            .onChange(of: vm.toast) { _, toast in
                guard let toast, stack.isFrontmost(hostID, owner: owner) else { return }
                Self.announce(toast)
            }
    }

    /// Text VoiceOver speaks for a toast.
    static func announcement(for toast: JournalViewModel.Toast) -> String {
        W2ShellToastAnnouncement.text(message: toast.message, actionLabel: toast.actionLabel, isError: toast.isError)
    }

    static func announce(_ toast: JournalViewModel.Toast) {
        AccessibilityNotification.Announcement(announcement(for: toast)).post()
    }

    /// The toast's button: runs Undo (`performUndo`, the window's undo
    /// manager — the same history as Edit ▸ Undo) when the toast carries an
    /// action, then dismisses it. Undo reports what it restored in a toast of its own,
    /// which stays up.
    static func handleAction(_ toast: JournalViewModel.Toast, vm: JournalViewModel) {
        if toast.actionLabel != nil { vm.performUndo() }
        if vm.toast == toast { vm.toast = nil }
    }
}

// MARK: - Toast

struct ToastView: View {
    let toast: JournalViewModel.Toast
    /// ⌘Z runs the toast's action. Only while nothing in the window edits
    /// text, so it never takes ⌘Z from the editor or the palette field.
    var undoShortcutActive = false
    let onAction: () -> Void
    private let theme = ThemeManager.shared

    init(toast: JournalViewModel.Toast, undoShortcutActive: Bool = false, onAction: @escaping () -> Void) {
        self.toast = toast
        self.undoShortcutActive = undoShortcutActive
        self.onAction = onAction
    }

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: toast.isError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                .font(OmegaTheme.font(.caption))
                .foregroundStyle(toast.isError ? .orange : .green)
                .accessibilityHidden(true)
            Text(toast.message)
                .font(OmegaTheme.font(.caption, .medium))
                .foregroundStyle(theme.titleTextColor)
                .accessibilityLabel(toast.isError ? "Error: \(toast.message)" : toast.message)
            if let label = toast.actionLabel {
                Button(label, action: onAction)
                    .buttonStyle(.plain)
                    .font(OmegaTheme.font(.meta, .semibold))
                    .foregroundStyle(theme.accentColor)
                    // Tab-reachable with Full Keyboard Access; ⌘Z otherwise.
                    .keyboardShortcut(undoShortcutActive && label.lowercased() == "undo"
                                      ? KeyboardShortcut("z", modifiers: .command) : nil)
                    .help(undoShortcutActive ? "\(label) (⌘Z)" : label)
                    .accessibilityHint(undoShortcutActive ? "Or press Command-Z" : "")
            }
        }
        .accessibilityElement(children: .contain)
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .ojGlass(.floatingPanel, in: Capsule(), tint: theme.accentColor) { toast in
            toast
                .background(
                    Capsule()
                        .fill(theme.cardColor)
                        .shadow(color: .black.opacity(0.3), radius: 12, y: 4)
                )
                .overlay(
                    Capsule().strokeBorder(theme.accentColor.opacity(0.2), lineWidth: 1)
                )
        }
    }
}
