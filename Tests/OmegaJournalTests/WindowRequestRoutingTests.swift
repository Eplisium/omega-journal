import AppKit
import Foundation
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// Typed per-window requests (`WindowRequests`) and the one hidden-lock path
/// replaced NotificationCenter broadcasts that every window received.
@Suite("Window requests and the hidden-lock path", .serialized)
@MainActor
struct WindowRequestRoutingTests {
    init() { TestHost.prepare() }

    private static func window() -> NSWindow {
        NSWindow(contentRect: .init(x: 0, y: 0, width: 10, height: 10), styleMask: .titled,
                 backing: .buffered, defer: true)
    }

    /// Two journal windows on one journal, each with its commands, registered
    /// in a private registry whose key window is `b`'s.
    private static func twoWindows(_ journal: TestJournal, _ other: TestJournal? = nil)
        -> (W2ShellWindowRegistry, JournalViewModel, W2ShellWindowCommands, JournalViewModel, W2ShellWindowCommands) {
        let a = JournalViewModel(database: journal.db)
        let b = JournalViewModel(database: (other ?? journal).db)
        let ca = W2ShellWindowCommands(); ca.vm = a
        let cb = W2ShellWindowCommands(); cb.vm = b
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        let (wa, wb) = (window(), window())
        registry.register(a, commands: ca)
        registry.register(b, commands: cb)
        registry.attach(window: wa, to: a)
        registry.attach(window: wb, to: b)
        registry.keyWindow = { wb }
        registry.mainWindow = { nil }
        return (registry, a, ca, b, cb)
    }

    @Test("a menu command reaches only the focused window's views")
    func commandReachesFocusedWindowOnly() throws {
        try withTestJournal("requests") { journal in
            let (registry, a, ca, b, cb) = Self.twoWindows(journal)
            defer { registry.unregister(a); registry.unregister(b) }
            let target = try #require(registry.commandTarget())
            #expect(target === b)
            let commands = try #require(registry.commands(for: target))
            #expect(commands === cb)

            let cases: [(W2ShellMenuCommandID, WindowRequest)] = [
                (.askJournal, .askJournal), (.suggestTitleAndTags, .writingHelp), (.goDeeper, .goDeeper),
                (.nextEntry, .step(1)), (.previousEntry, .step(-1)), (.formatBold, .format(.bold)),
                (.formatDivider, .format(.divider)),
            ]
            for (id, request) in cases {
                let focused = W2ShellCommandContext(state: cb.state(assistAvailable: true), actions: cb)
                W2ShellMenuCommands.run(id, focused: focused)
                #expect(b.windowRequests.latest?.request == request, "\(id)")
                #expect(a.windowRequests.latest == nil, "\(id) leaked into the other window")
            }
            // The other window's own commands reach only it.
            ca.perform(.formatItalic)
            #expect(a.windowRequests.latest?.request == .format(.italic))
            #expect(b.windowRequests.latest?.request == .format(.divider))
        }
    }

    @Test("a request acts once: taking it clears it; a non-matching take leaves it")
    func requestsAreTakenOnce() {
        let requests = WindowRequests()
        requests.send(.step(-1))
        #expect(!requests.take(.focusSearch))
        #expect(requests.take { if case .step(let d) = $0 { d } else { nil } } == -1)
        #expect(requests.latest == nil)
        #expect(requests.take { if case .step(let d) = $0 { d } else { nil } } == nil)
        requests.send(.newEntry)
        let first = requests.latest
        requests.send(.newEntry)
        #expect(requests.latest != first, "a repeat is a new delivery (onChange fires again)")
    }

    @Test("Quick Capture is saved by the command-target window only")
    func quickCaptureGoesToTarget() {
        QuickCaptureInbox.removeAll()
        defer { QuickCaptureInbox.removeAll() }
        let other = TestJournal("requests-capture-b")
        defer { other.remove() }
        withTestJournal("requests-capture") { journal in
            // Separate journals, so where the capture was saved shows who drained it.
            let (registry, a, _, b, _) = Self.twoWindows(journal, other)
            defer { registry.unregister(a); registry.unregister(b) }
            let before = other.db.fetchAllEntriesForExport().count
            QuickCaptureInbox.removeAll()
            // `submit` delivers through the shared registry, which has no window
            // in tests (and the launch gate never passes there), so it stays queued.
            QuickCaptureInbox.submit(QuickCaptureItem(body: "routed capture", mood: .good, tags: []))
            #expect(QuickCaptureInbox.pendingCount == 1)
            W2ShellQuickCaptureKeeper.deliver(registry: registry, gatePassed: true)
            #expect(QuickCaptureInbox.pendingCount == 0)
            #expect(other.db.fetchAllEntriesForExport().count == before + 1, "saved exactly once, by the key window")
            #expect(b.entries.contains { $0.body == "routed capture" })
            #expect(!journal.db.fetchAllEntriesForExport().contains { $0.body == "routed capture" },
                    "the other window did not drain it")
        }
    }

    @Test("a Siri / Shortcuts command runs once, in the command-target window")
    func appCommandGoesToTarget() {
        AppCommandInbox.removeAll()
        defer { AppCommandInbox.removeAll() }
        let other = TestJournal("requests-intent-b")
        defer { other.remove() }
        withTestJournal("requests-intent") { journal in
            let (registry, a, ca, b, cb) = Self.twoWindows(journal, other)
            defer { registry.unregister(a); registry.unregister(b) }
            var selectionA: SidebarItem? = .today
            var selectionB: SidebarItem? = .today
            ca.selection = Binding(get: { selectionA }, set: { selectionA = $0 })
            cb.selection = Binding(get: { selectionB }, set: { selectionB = $0 })
            // `submit` delivers through the shared registry (no windows in tests): queued.
            AppCommandInbox.submit(.newEntry(title: "From Siri", body: "routed", mood: nil))
            #expect(AppCommandInbox.pendingCount == 1)
            AppCommandHandling.deliver(registry: registry)
            #expect(AppCommandInbox.pendingCount == 0)
            #expect(other.db.fetchAllEntriesForExport().contains { $0.title == "From Siri" })
            #expect(!journal.db.fetchAllEntriesForExport().contains { $0.title == "From Siri" })
            #expect(selectionB == .all && selectionA == .today)
        }
    }

    @Test("a hidden lock reaches every window exactly once", .lockState)
    func hiddenLockReachesEveryWindowOnce() async throws {
        let journalA = TestJournal("lock-a")
        let journalB = TestJournal("lock-b")
        defer { journalA.remove(); journalB.remove() }
        BiometricAuth.shared.setAuthenticatedForTesting(true)
        defer { BiometricAuth.shared.setAuthenticatedForTesting(false) }
        let a = JournalViewModel(database: journalA.db)
        let b = JournalViewModel(database: journalB.db)
        let registry = W2ShellWindowRegistry(observeKeyWindows: false)
        registry.keyWindow = { nil }
        registry.mainWindow = { nil }
        registry.register(b, kind: .entry)
        registry.register(a)
        defer { registry.unregister(a); registry.unregister(b) }

        let ha = a.createEntry(title: "A secret", body: "a", isHidden: true)
        let hb = b.createEntry(title: "B secret", body: "b", isHidden: true)
        var editedA = ha; editedA.body = "a typed before the lock"
        var editedB = hb; editedB.body = "b typed before the lock"
        // Long debounce: only the lock's flush can write the typed text.
        a.autosaveDelay = .seconds(600)
        b.autosaveDelay = .seconds(600)
        a.autoSave(editedA)
        b.autoSave(editedB)
        #expect(a.editingEntryId == ha.id && b.editingEntryId == hb.id)
        a.toast = nil; b.toast = nil

        registry.lockHiddenEntriesEverywhere()
        #expect(!BiometricAuth.shared.isAuthenticated)
        #expect(a.editingEntryId == nil, "the window in front closes its hidden editor at once")
        #expect(await TestWait.until { b.editingEntryId == nil }, "the other window reacts to the session change")
        #expect(a.toast?.message == "Hidden entries locked")
        #expect(b.toast == nil, "one lock, one toast")
        #expect(journalA.db.fetchEntry(id: ha.id)?.body == "a typed before the lock")
        #expect(journalB.db.fetchEntry(id: hb.id)?.body == "b typed before the lock")

        // Locking again is a no-op everywhere (no second toast, nothing reopens).
        a.toast = nil
        registry.lockHiddenEntriesEverywhere()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            DispatchQueue.main.async { @Sendable in done.resume() }
        }
        #expect(a.toast == nil && b.toast == nil)
        #expect(a.editingEntryId == nil && b.editingEntryId == nil)
    }
}
