import AppKit
import SwiftUI
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

/// ReadView's body-derived work is memoised (stamp split, backlinks) and its
/// extracted pieces keep the hidden-entry masking rules.
@MainActor
@Suite("Reader view", .serialized)
struct ReaderViewTests {
    private func settle(_ window: NSWindow, _ hosting: NSView) {
        for _ in 0..<3 {
            hosting.layoutSubtreeIfNeeded()
            window.displayIfNeeded()
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        }
    }

    /// Yields for real so `.task` work (main-actor jobs) runs, then lays out.
    private func drain(_ window: NSWindow, _ hosting: NSView) async throws {
        for _ in 0..<3 {
            try await Task.sleep(for: .milliseconds(60))
            settle(window, hosting)
        }
    }

    @Test("the stamp split is memoised per body")
    func bodyPartsMemoised() {
        W2EditReaderCache.reset()
        let body = EntryStampCodec.join(stamp: EntryStamp(location: "Lisbon"), rest: "Hello there")
        func splits(_ b: String) -> Int { W2EditReaderCache.bodyPartsSplits[b.hashValue] ?? 0 }
        let before = splits(body)
        let a = W2EditReaderCache.bodyParts(of: body)
        let b = W2EditReaderCache.bodyParts(of: body)
        #expect(splits(body) == before + 1)
        #expect(a.rest == "Hello there" && b.rest == a.rest && a.stamp == b.stamp)
        #expect(a.stamp?.location == "Lisbon")
        let otherBefore = splits("Other")
        _ = W2EditReaderCache.bodyParts(of: "Other")
        #expect(splits("Other") == otherBefore + 1)
    }

    @Test("a locked header shows mood and date only, and no tags")
    func headerMasking() {
        let now = Date()
        let entry = JournalEntry(id: "reader-mask", title: "Secret", body: String(repeating: "word ", count: 300),
                                 mood: .neutral, tags: ["private"], createdAt: now, updatedAt: now, isPinned: false,
                                 isFavorite: false, isArchived: false, deletedAt: nil, isHidden: true, attachments: [])
        let locked = ReaderHeader.chips(for: entry, stampSummary: "Lisbon · Sunny", isContentLocked: true)
        let open = ReaderHeader.chips(for: entry, stampSummary: "Lisbon · Sunny", isContentLocked: false)
        #expect(locked.count == 2)
        #expect(!locked.contains { $0.contains("Lisbon") || $0.contains("word") || $0.contains("min") })
        #expect(open.contains { $0.contains("Lisbon") })
        #expect(open.count > locked.count)
        #expect(ReaderHeader.visibleTags(for: entry, isContentLocked: true).isEmpty)
        #expect(ReaderHeader.visibleTags(for: entry, isContentLocked: false) == ["private"])
    }

    @Test("re-rendering the reader neither re-splits the body nor rescans backlinks")
    func rendersReuseWork() async throws {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        // Own database: other suites writing the shared one would (rightly) move the backlink key.
        let (root, db) = DataSafetyTests.makeDB()
        defer { try? FileManager.default.removeItem(at: root) }
        let vm = JournalViewModel(database: db)
        let target = vm.createEntry(title: "Reader Target \(UUID().uuidString.prefix(6))", body: "Target body.")
        let linker = vm.createEntry(title: "Linker", body: "See [[\(target.title)]].")
        vm.stopEditing()
        defer {
            vm.flushPendingSave()
            vm.db.hardDeleteEntry(id: target.id)
            vm.db.hardDeleteEntry(id: linker.id)
        }
        let current = try #require(vm.entry(id: target.id))
        let hosting = NSHostingView(rootView: ReadView(vm: vm, entry: current))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 700),
                              styleMask: [.titled, .resizable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = hosting
        defer { window.contentView = nil; window.close() }
        try await drain(window, hosting)
        try await drain(window, hosting)
        // Counters keyed by this entry / body: other suites may render readers
        // while this test awaits.
        func scansNow() -> Int { BacklinksPanel.backlinkScans[target.id] ?? 0 }
        func splitsNow() -> Int { W2EditReaderCache.bodyPartsSplits[current.body.hashValue] ?? 0 }
        #expect(scansNow() > 0)

        // Other suites lock/unlock the shared session while this test awaits;
        // each change rightly rescans once, so count them.
        final class Owner {}
        let owner = Owner()
        var lockChanges = 0
        BiometricAuth.shared.observeSessionChanges(owner: owner) { lockChanges += 1 }
        let scans = scansNow()
        let splits = splitsNow()
        let renders = ReadView.bodyEvaluations
        for _ in 0..<3 {
            hosting.rootView = ReadView(vm: vm, entry: current)
            try await drain(window, hosting)
        }
        #expect(ReadView.bodyEvaluations - renders >= 3, "the reader did re-render")
        #expect(scansNow() - scans <= lockChanges, "no backlink rescan without a pool or lock change")
        #expect(splitsNow() <= splits + 1, "at most one re-split (another reader may have evicted the one-body memo)")

        // Another entry's edit can change backlinks: one rescan.
        let linkerNow = try #require(vm.entry(id: linker.id))
        vm.updateBody("No link any more.", for: linkerNow)
        try await drain(window, hosting)
        #expect(scansNow() > scans)
        withExtendedLifetime(owner) {}
    }
}
