import AppKit
import Foundation
import SwiftUI
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// Views reach storage through `JournalViewModel+ViewSupport` (never `vm.db`
/// in a body or action), backup work is serial, and the custom-theme pickers
/// follow the live theme.
@Suite("View support adapters", .serialized)
@MainActor
struct ViewSupportAdapterTests {
    private func makeVM() -> (JournalViewModel, URL) {
        _ = NSApplication.shared
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("omega-view-support-\(UUID().uuidString)", isDirectory: true)
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("a", isDirectory: true).path)
        let vm = JournalViewModel(database: db)
        vm.saveDebounce?.cancel()
        return (vm, root)
    }

    @Test("database location and Smart Assist settings come from the VM's own database")
    func settingsAdapters() {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(vm.journalDatabaseURL.path == vm.db.dbPath)
        #expect(vm.journalDatabaseURL.lastPathComponent == "j.sqlite3")

        SmartAssist.setIncludesHidden(true, db: vm.db)
        #expect(vm.smartAssistIncludesHidden())
        SmartAssist.setIncludesHidden(false, db: vm.db)
        #expect(!vm.smartAssistIncludesHidden())
        #expect(vm.smartAssistEnabled() == SmartAssist.isEnabled(vm.db))
        #expect(vm.isJournalBackupsFolder(vm.db.backupsDirectory))
        #expect(!vm.isJournalBackupsFolder(root))
    }

    @Test("all-notebook reads include other notebooks, and unsaved edits on screen win")
    func allNotebooks() throws {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        let other = try #require(vm.db.createJournal(name: "Other"))
        var elsewhere = JournalEntry.new()
        elsewhere.title = "VS elsewhere"
        elsewhere.journalId = other.id
        #expect(vm.db.saveEntry(elsewhere))
        let here = vm.createEntry(title: "VS here", body: "stored")
        // An edit on screen that storage hasn't seen yet.
        if let i = vm.entries.firstIndex(where: { $0.id == here.id }) { vm.entries[i].title = "VS here edited" }

        let all = vm.allNotebookEntries()
        #expect(all.contains { $0.id == elsewhere.id })
        #expect(all.first { $0.id == here.id }?.title == "VS here edited")
    }

    @Test("backup, integrity, verify and restore run through the VM and reload state")
    func backupRoundTrip() async throws {
        let (vm, root) = makeVM()
        defer { try? FileManager.default.removeItem(at: root) }
        _ = vm.createEntry(title: "VS kept", body: "before the backup")
        let made = try #require(await vm.backUpNow())
        let integrity = await vm.checkJournalIntegrity()
        #expect(integrity.ok)

        let backup = try #require(vm.backupPanelState().backups.first { $0.url.lastPathComponent == made.lastPathComponent })
        guard case .success(let verified) = await vm.verifyBackup(backup) else {
            Issue.record("verify failed"); return
        }
        #expect(verified.entryCount == 1)

        _ = vm.createEntry(title: "VS after", body: "made after the backup")
        #expect(vm.entries.count == 2)
        guard case .success = await vm.restoreBackup(backup) else {
            Issue.record("restore failed"); return
        }
        #expect(vm.entries.map(\.title) == ["VS kept"])
    }

    @Test("backup work is serial: a second operation is refused while one runs")
    func backupWorkIsSerial() async {
        let work = BackupWork()
        var gate: CheckedContinuation<Void, Never>?
        let first = Task { @MainActor in
            await work.run(.restore) {
                await withCheckedContinuation { gate = $0 }
                return 1
            }
        }
        while gate == nil { await Task.yield() }
        #expect(work.running == .restore)
        #expect(work.isBusy)
        let refused = await work.run(.verify) { 2 }
        #expect(refused == nil)
        gate?.resume()
        #expect(await first.value == 1)
        #expect(!work.isBusy)
        #expect(await work.run(.integrity) { 3 } == 3)
    }

    @Test("custom-theme pickers re-seed from the live theme")
    func customColorsFollowTheme() {
        _ = NSApplication.shared
        let theme = ThemeManager.shared
        let seeded = CustomThemeColors(theme: theme)
        #expect(seeded == CustomThemeColors.liveKey(theme))
        #expect(seeded.accent == theme.accentColor && seeded.card == theme.cardColor)
        // A different live accent is a different key, so `onChange` re-seeds.
        var stale = seeded
        stale.accent = seeded.accent == .red ? .blue : .red
        #expect(stale != CustomThemeColors.liveKey(theme))
    }
}
