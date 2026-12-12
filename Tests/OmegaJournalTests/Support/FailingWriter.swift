import Foundation
@testable import OmegaJournal

/// A write failure thrown through `JournalViewModel.saveWriterOverride`. The
/// message deliberately embeds the entry body so privacy tests can prove the
/// body never reaches user-facing text.
struct InjectedSaveError: Error, LocalizedError {
    let text: String
    var errorDescription: String? { text }
}

/// Toggleable failing writer installed through `saveWriterOverride`. While
/// `failing` is true every write throws; afterwards it delegates to the real
/// database write. `attempts` counts every call.
@MainActor
final class FailingWriter {
    var failing = true
    var attempts = 0
    var message = "Save failed: disk I/O error"

    init(failing: Bool = true) { self.failing = failing }

    func install(on vm: JournalViewModel) {
        vm.saveWriterOverride = { [weak self, weak vm] entry in
            guard let self, let vm else { return }
            self.attempts += 1
            if self.failing { throw InjectedSaveError(text: "\(self.message) [\(entry.body)]") }
            try vm.db.saveEntryChecked(entry)
        }
    }
}
