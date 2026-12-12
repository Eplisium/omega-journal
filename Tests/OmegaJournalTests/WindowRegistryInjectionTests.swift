import Foundation
import Testing
@testable import OmegaJournal

/// One window registry owns "the window in front" and the database error
/// hook; window models get their collaborators injected.
@Suite("Window registry ownership and model injection", .serialized)
@MainActor
struct WindowRegistryInjectionTests {
    private static func rejectUpdates(_ db: DatabaseManager) -> Bool {
        db.exec("CREATE TRIGGER reject_entry_update BEFORE UPDATE ON entries BEGIN SELECT RAISE(ABORT, 'test failure'); END;")
    }

    @Test("a model never takes db.onError; failures wait until a window shows them")
    func modelLeavesErrorHookToRegistry() {
        withTestJournal("registry-errors") { journal in
            let vm = JournalViewModel(database: journal.db)
            #expect(journal.db.onError == nil)
            let entry = vm.createEntry(title: "Synthetic", body: "body")
            #expect(Self.rejectUpdates(journal.db))
            vm.togglePin(entry)
            #expect(vm.toast == nil, "no window yet: nothing to show it on")
            #expect(!journal.db.pendingErrors.isEmpty, "buffered, not dropped")

            let registry = W2ShellWindowRegistry(observeKeyWindows: false)
            registry.register(vm)
            defer { registry.unregister(vm) }
            #expect(vm.toast?.isError == true, "registering hands the buffered failure to the window")
            #expect(journal.db.pendingErrors.isEmpty)
        }
    }

    @Test("a model created later on the same journal doesn't steal the error router")
    func laterModelKeepsRouter() throws {
        try withTestJournal("registry-router") { journal in
            let registry = W2ShellWindowRegistry(observeKeyWindows: false)
            registry.keyWindow = { nil }
            registry.mainWindow = { nil }
            let front = JournalViewModel(database: journal.db)
            registry.register(front)
            defer { registry.unregister(front) }
            let entry = front.createEntry(title: "Synthetic", body: "body")
            front.stopEditing()
            // A temporary model (Quick Capture drain, a window still appearing).
            let temporary = JournalViewModel(database: journal.db)
            #expect(Self.rejectUpdates(journal.db))
            front.toast = nil
            temporary.togglePin(try #require(temporary.entry(id: entry.id)))
            #expect(front.toast?.isError == true, "the window in front still shows database failures")
            #expect(temporary.toast == nil)
        }
    }

    @Test("collaborators are injected; a private journal gets private goals")
    func injectedCollaborators() {
        withTestJournal("registry-di") { journal in
            let auth = BiometricAuth(forTesting: (), db: journal.db)
            let goals = GoalManager(db: journal.db, auth: auth)
            let vm = JournalViewModel(database: journal.db, auth: auth, goals: goals)
            #expect(vm.auth === auth && vm.goals === goals)
            let defaulted = JournalViewModel(database: journal.db)
            #expect(defaulted.goals !== GoalManager.shared, "never the shared journal's goal settings")
            #expect(defaulted.auth === BiometricAuth.shared)
        }
    }

    @Test("the model's hidden gate and lock use its injected session, not the app's")
    func injectedSessionDrivesHiddenGate() {
        withTestJournal("registry-auth") { journal in
            let auth = BiometricAuth(forTesting: (), db: journal.db)
            let vm = JournalViewModel(database: journal.db, auth: auth)
            let sharedBefore = BiometricAuth.shared.isAuthenticated
            #expect(vm.hiddenLocked)
            #expect(vm.intentHiddenLocked)
            auth.setAuthenticatedForTesting(true)
            #expect(vm.isSessionUnlocked)
            #expect(!vm.intentHiddenLocked)
            vm.lockHiddenEntries()
            #expect(!auth.isAuthenticated, "locks the injected session")
            #expect(BiometricAuth.shared.isAuthenticated == sharedBefore, "the app's session is untouched")
        }
    }
}
