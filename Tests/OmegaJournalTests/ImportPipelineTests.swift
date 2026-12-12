import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// ImportPipeline (data #8): one VM-free pipeline and one report type for
/// every importer; attachment failures are counted; hidden state round-trips
/// through archives and folder imports are never hidden.
@MainActor
@Suite("Import pipeline", .serialized)
struct ImportPipelineTests {
    @Test("the pipeline imports without a view model and keeps hidden archive entries hidden")
    func archiveRoundTripKeepsHidden() throws {
        let (root, db) = W2DataEnv.tempDB("pipe-hidden")
        defer { try? FileManager.default.removeItem(at: root) }
        var secret = JournalEntry.new()
        secret.title = "Private"
        secret.isHidden = true
        var open = JournalEntry.new()
        open.title = "Public"
        let data = try ExportManager.jsonData([secret, open], db: db)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let export = try decoder.decode(ExportManager.JSONExport.self, from: data)

        let (otherRoot, other) = W2DataEnv.tempDB("pipe-hidden-b")
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let stored = try #require(ImportPipeline.storedEntries(other))
        let outcome = ImportPipeline.run(export.entries.map(ImportPipeline.pending(from:)), into: other, known: stored)
        #expect(outcome.failure == nil)
        #expect(outcome.report.added == 2)
        #expect(other.fetchEntry(id: secret.id)?.isHidden == true)
        #expect(other.fetchEntry(id: open.id)?.isHidden == false)
        // Same file again: ids are the duplicate check.
        let again = ImportPipeline.run(export.entries.map(ImportPipeline.pending(from:)), into: other,
                                       known: try #require(ImportPipeline.storedEntries(other)))
        #expect(again.report.added == 0 && again.report.alreadyPresent == 2)
    }

    @Test("folder and markdown imports are never hidden")
    func folderImportsNeverHidden() throws {
        let rec = ImportedEntry(title: "Folder note", body: "b", createdAt: Date(timeIntervalSince1970: 1_700_000_000))
        let item = ImportPipeline.pending(from: rec, extraTag: "imported", adoptSourceIds: false, attachments: [])
        #expect(item.entry.isHidden == false)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("oj-pipe-md-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let md = dir.appendingPathComponent("n.md")
        try "---\ntitle: Front\nhidden: true\n---\nbody".write(to: md, atomically: true, encoding: .utf8)
        #expect(try #require(ImportPipeline.pending(fromMarkdownFile: md)).entry.isHidden == false)
    }

    @Test("an attachment that can't be read is counted as failed, not silently dropped")
    func unreadableAttachmentIsCounted() throws {
        let (root, db) = W2DataEnv.tempDB("pipe-att")
        defer { try? FileManager.default.removeItem(at: root) }
        let rec = ImportedEntry(title: "With files", body: "b", createdAt: Date(timeIntervalSince1970: 1_700_000_100))
        let item = ImportPipeline.pending(from: rec, extraTag: "x", adoptSourceIds: false, attachments: [
            PendingImportAttachment(name: "ok.png", load: { Data("png".utf8) }),
            PendingImportAttachment(name: "gone.png", load: { nil }),
        ])
        let outcome = ImportPipeline.run([item], into: db, known: try #require(ImportPipeline.storedEntries(db)))
        #expect(outcome.report.added == 1)
        #expect(outcome.report.attachmentsAdded == 1)
        #expect(outcome.report.attachmentsFailed == 1)
        #expect(outcome.report.hasProblems)
    }

    @Test("a notes-folder import reports an unreadable attachment in its toast")
    func notesFolderToastCountsFailedAttachment() throws {
        let (root, db) = W2DataEnv.tempDB("pipe-notes")
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644],
                                                   ofItemAtPath: root.appendingPathComponent("vault/pic.png").path)
            try? FileManager.default.removeItem(at: root)
        }
        let vault = root.appendingPathComponent("vault", isDirectory: true)
        try FileManager.default.createDirectory(at: vault, withIntermediateDirectories: true)
        try "# Trip\n\n![[pic.png]]".write(to: vault.appendingPathComponent("trip.md"), atomically: true, encoding: .utf8)
        let pic = vault.appendingPathComponent("pic.png")
        try Data("png".utf8).write(to: pic)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: pic.path)
        guard (try? Data(contentsOf: pic)) == nil else { return }   // running as root: can't make it unreadable
        let vm = JournalViewModel(database: db)
        let report = vm.importNotesFolder(from: vault)
        #expect(report.added == 1)
        #expect(report.attachmentsFailed == 1)
        #expect(vm.toast?.message.contains("1 attachment couldn't be saved") == true)
        #expect(vm.toast?.isError == true)
    }

    @Test("a rolled-back import counts nothing and says so once")
    func rollbackReportsFailure() throws {
        let (root, db) = W2DataEnv.tempDB("pipe-rollback")
        defer { try? FileManager.default.removeItem(at: root) }
        #expect(db.exec("CREATE TEMP TRIGGER no_insert BEFORE INSERT ON main.entries BEGIN SELECT RAISE(ABORT, 'blocked'); END;"))
        let rec = ImportedEntry(title: "Blocked", body: "b", createdAt: Date(timeIntervalSince1970: 1_700_000_200))
        let vm = JournalViewModel(database: db)
        let report = vm.importRecords([rec], attachmentRoot: nil, extraTag: "x")
        #expect(report.added == 0)
        #expect(report.failure == ImportPipeline.Failure.rolledBack.message)
        #expect(db.fetchAllEntriesForExport().isEmpty)
    }
}
