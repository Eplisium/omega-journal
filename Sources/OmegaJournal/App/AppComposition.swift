import Foundation

// MARK: - Composition root

/// The one place the app's process-wide instances are chosen for a window's
/// model. Views and services receive them from the model (`vm.db`, `vm.auth`,
/// `vm.goals`) instead of reading the singletons; `JournalViewModel`'s own
/// defaults exist for tests.
extension JournalViewModel {
    static func forApp() -> JournalViewModel {
        JournalViewModel(database: .shared, auth: .shared, goals: .shared, spotlight: .shared)
    }
}
