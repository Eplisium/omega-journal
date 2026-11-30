import AppKit
import SwiftUI
import OmegaJournalCore

// MARK: - Open in New Window (one entry per window)

/// A window showing one entry (File ▸ Open in New Window, ⌥⌘O, or ⌥-double-
/// click in the list). It has its own launch gate — restored at launch, it
/// must not touch the database before the key is adopted — its own model, and
/// the same App Lock cover as the journal window.
struct W2ShellEntryWindow: View {
    static let sceneID = "entry"
    let entryId: String?
    @State private var gate = LaunchGate()

    var body: some View {
        Group {
            if gate.isReady, let entryId {
                W2ShellEntryWindowContent(entryId: entryId)
                    .appLockGate()
            } else if gate.isReady {
                W2ShellEntryUnavailable()
            } else {
                ProgressView("Opening entry…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(minWidth: 520, minHeight: 420)
        .onAppear { gate.start() }
    }
}

struct W2ShellEntryUnavailable: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "doc.questionmark")
                .font(.system(size: 34, weight: .light))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text("This entry isn't available")
                .font(.title3.weight(.semibold))
            Text("It may have been deleted or moved to the Trash.")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .combine)
    }
}

struct W2ShellEntryWindowContent: View {
    let entryId: String
    @LazyState private var vm: JournalViewModel
    @State private var commands = W2ShellWindowCommands(isEntryWindow: true)
    private let theme = ThemeManager.shared
    @Environment(\.undoManager) private var undoManager

    init(entryId: String, viewModel: @autoclosure @escaping () -> JournalViewModel = JournalViewModel()) {
        self.entryId = entryId
        _vm = LazyState(wrappedValue: viewModel())
    }

    var body: some View {
        let entry = vm.entry(id: entryId)
        let title = W2ShellWindowTitle.compute(
            section: entry.map { W2ShellEntryWindowContent.dateLine($0.createdAt) }, entryTitle: entry?.displayTitle,
            entryIsHidden: entry?.isHidden ?? false, hiddenLocked: vm.hiddenLocked,
            isEditing: vm.editingEntryId == entryId, appLocked: AppLockManager.shared.isLocked)
        ZStack(alignment: .top) {
            theme.backgroundColor.ignoresSafeArea()
            if let editing = vm.editingEntry, editing.id == entryId {
                EditorView(vm: vm, entry: editing)
                    .id(editing.id)
            } else if let entry, !entry.isTrashed {
                ReadView(vm: vm, entry: entry)
                    .id(entry.id)
            } else {
                W2ShellEntryUnavailable()
            }
        }
        .modifier(WindowToastHost(vm: vm))
        .onAppear { vm.attachUndoManager(undoManager) }
        .onChange(of: undoManager) { _, manager in vm.attachUndoManager(manager) }
        .tint(theme.accentColor)
        .preferredColorScheme(theme.colorScheme)
        .environment(vm)
        .navigationTitle(title.title)
        .navigationSubtitle(title.subtitle)
        .onAppear {
            if vm.selectedEntryId != entryId { vm.selectedEntryId = entryId }
            // A window restored at launch may be the only one: it starts the
            // launch housekeeping too (no-op once a journal window has).
            DispatchQueue.main.async { vm.db.runDeferredMaintenance() }
        }
        .modifier(W2ShellCommandPublishing(vm: vm, commands: commands, entryId: entryId))
        .modifier(W2ShellWindowRegistration(vm: vm, kind: .entry, commands: commands))
        .modifier(W2ShellHiddenRelock(vm: vm))
    }

    static func dateLine(_ date: Date) -> String {
        date.formatted(date: .long, time: .omitted)
    }
}

// MARK: - Hidden entries re-lock in every window

/// `lockHiddenEntries()` closes the hidden editor only in the window that
/// ran it; the shared session lock is app-wide. When the session locks,
/// every window closes a hidden entry's editor (after flushing it).
struct W2ShellHiddenRelock: ViewModifier {
    let vm: JournalViewModel

    func body(content: Content) -> some View {
        content.onChange(of: BiometricAuth.shared.isAuthenticated) { _, unlocked in
            if !unlocked { W2ShellWindowRegistry.closeHiddenEditor(vm) }
        }
    }
}

// MARK: - Activity (App Lock idle timer, hidden-entry idle relock)

/// Key and mouse input in any of the app's windows counts as "using
/// Omega Journal": it resets App Lock's idle timer and pushes out the hidden
/// entries' idle relock (`BiometricAuth.noteActivity`, which had no caller).
/// A local monitor sees only this app's events and never reads key contents.
@MainActor
enum W2ShellActivityMonitor {
    private static var monitor: Any?
    private static var lastNoted = Date.distantPast
    /// Events closer together than this are one interaction (cheap per keystroke).
    static let throttle: TimeInterval = 1

    static func install() {
        guard monitor == nil else { return }
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown, .scrollWheel]
        monitor = NSEvent.addLocalMonitorForEvents(matching: mask) { event in
            MainActor.assumeIsolated { noteActivity() }
            return event
        }
    }

    static func noteActivity(now: Date = Date(), lock: AppLockManager? = nil, auth: BiometricAuth? = nil) {
        guard now.timeIntervalSince(lastNoted) >= throttle else { return }
        lastNoted = now
        (lock ?? AppLockManager.shared).noteInteraction(now: now)
        (auth ?? BiometricAuth.shared).noteActivity()
    }

    #if DEBUG
    static func resetThrottleForTesting() { lastNoted = .distantPast }
    #endif
}
