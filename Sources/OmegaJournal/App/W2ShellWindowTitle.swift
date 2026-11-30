import SwiftUI
import OmegaJournalCore

// MARK: - Journal window title

/// Title bar / Window menu / Mission Control name for a journal window: the
/// shown entry's title (or "Hidden entry"), with the section as subtitle.
/// Replaces the app name the unified toolbar drew over every screen.
struct W2ShellMainWindowTitle: ViewModifier {
    let vm: JournalViewModel
    let selection: SidebarItem?

    func body(content: Content) -> some View {
        let title = Self.title(vm: vm, selection: selection, appLocked: AppLockManager.shared.isLocked)
        content
            .navigationTitle(title.title)
            .navigationSubtitle(title.subtitle)
    }

    static func title(vm: JournalViewModel, selection: SidebarItem?, appLocked: Bool) -> W2ShellWindowTitle {
        let item = selection ?? .today
        let shown: JournalEntry? = vm.editingEntry
            ?? (item.workspace.usesEntryCollection ? vm.selectedEntry : nil)
        return W2ShellWindowTitle.compute(
            section: sectionTitle(item, vm: vm), entryTitle: shown?.displayTitle,
            entryIsHidden: shown?.isHidden ?? false, hiddenLocked: vm.hiddenLocked,
            isEditing: vm.isEditing, appLocked: appLocked)
    }

    /// "Smart Folder" is the generic title; use the folder's own name.
    static func sectionTitle(_ item: SidebarItem, vm: JournalViewModel) -> String {
        if case .smartFolder(let id) = item, let folder = vm.smartFolders.first(where: { $0.id == id }) {
            return folder.name
        }
        return item.title
    }
}

// MARK: - First journal window, once per process

@MainActor
enum W2ShellContentLaunch {
    private static var didRun = false

    /// Runs after the launch gate, in the first journal window: the legacy
    /// reminder migration (and its one-time toast) and TipKit.
    static func runOnce(vm: JournalViewModel) {
        guard !didRun else { return }
        didRun = true
        NotificationManager.migrateLegacyReminder(db: vm.db)
        if let notice = NotificationManager.pendingMigrationNotice {
            NotificationManager.pendingMigrationNotice = nil
            vm.showToast(notice)
        }
        W2ShellTips.configureIfAppropriate()
    }

    #if DEBUG
    static func resetForTesting() { didRun = false }
    #endif
}
