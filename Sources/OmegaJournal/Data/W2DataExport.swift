import Foundation
import OmegaJournalCore

// MARK: - Honest full export

/// What a full (JSON / .ojenc) export actually wrote. The export used to write
/// "" for bodies it couldn't decrypt and silently drop unreadable attachments,
/// then report success; now those are counted and said out loud.
nonisolated struct W2DataExportReport: Equatable {
    /// Entries the export was asked for (after any hidden ones were left out).
    var requested = 0
    /// Entries written to the file.
    var exported = 0
    /// Entries left out because their body could not be decrypted (writing
    /// them with an empty body would let a later import block the real one).
    var undecryptable = 0
    var attachmentsExported = 0
    var attachmentsFailed = 0
    var revisionsFailed = 0
    /// Hidden entries left out because authentication was cancelled.
    var omittedHidden = 0
    /// Rows in the archive section (notebooks, templates, check-ins, habits…).
    var archiveRows = 0

    var isComplete: Bool {
        undecryptable == 0 && attachmentsFailed == 0 && revisionsFailed == 0 && omittedHidden == 0
    }

    /// "Exported 95 of 97 entries — 2 couldn't be decrypted" style copy.
    var summary: String {
        let total = requested + omittedHidden
        var head: String
        if exported == total {
            head = "Exported \(exported) \(exported == 1 ? "entry" : "entries")"
        } else {
            head = "Exported \(exported) of \(total) \(total == 1 ? "entry" : "entries")"
        }
        var problems: [String] = []
        if undecryptable > 0 { problems.append("\(undecryptable) couldn't be decrypted") }
        if omittedHidden > 0 { problems.append("\(omittedHidden) hidden not included (authentication cancelled)") }
        if attachmentsFailed > 0 {
            problems.append("\(attachmentsFailed) \(attachmentsFailed == 1 ? "attachment" : "attachments") couldn't be read")
        }
        if revisionsFailed > 0 {
            problems.append("\(revisionsFailed) earlier \(revisionsFailed == 1 ? "version" : "versions") couldn't be read")
        }
        if !problems.isEmpty { head += " — " + problems.joined(separator: ", ") }
        return head
    }
}

extension DatabaseManager {
    /// `exportRevisions`, also counting stored versions whose text couldn't be opened.
    func exportRevisionsCounted(for entry: JournalEntry) -> (revisions: [ExportManager.JSONRevision], failed: Int) {
        // One query, key loaded once. A failed read exports no history and
        // counts nothing as unopenable — what the old empty read did.
        guard let stored = revisionsWithBodies(entryId: entry.id) else { return ([], 0) }
        let opened = stored.revisions.map { r in
            ExportManager.JSONRevision(createdAt: r.revision.createdAt, title: r.revision.title, body: r.body, isAuto: r.revision.isAuto)
        }
        return (opened, stored.failed)
    }
}

extension ExportManager {
    /// The complete archive (format v7): every given entry whose body could be
    /// read, with attachments and version history, plus the archive section.
    /// Returns the bytes and an honest account of what was left out.
    static func fullArchiveData(_ entries: [JournalEntry], db: DatabaseManager,
                                omittedHidden: Int = 0) throws -> (data: Data, report: W2DataExportReport) {
        var report = W2DataExportReport()
        report.requested = entries.count
        report.omittedHidden = omittedHidden
        let readable = entries.filter { !db.isEntryUnreadable($0.id) }
        report.undecryptable = entries.count - readable.count
        report.exported = readable.count
        var attachmentsOK = 0, attachmentsFailed = 0, revisionsFailed = 0
        let archive = db.archiveSnapshot()
        report.archiveRows = archive.rowCount
        let data = try jsonData(readable, attachmentData: { attachment in
            let bytes = db.readAttachmentData(attachment)
            if bytes == nil { attachmentsFailed += 1 } else { attachmentsOK += 1 }
            return bytes
        }, revisionData: { entry in
            let counted = db.exportRevisionsCounted(for: entry)
            revisionsFailed += counted.failed
            return counted.revisions
        }, db: db, archive: archive)
        report.attachmentsExported = attachmentsOK
        report.attachmentsFailed = attachmentsFailed
        report.revisionsFailed = revisionsFailed
        return (data, report)
    }

    /// Writes the complete archive as JSON.
    @discardableResult
    static func exportFullArchiveJSON(_ entries: [JournalEntry], to url: URL, db: DatabaseManager,
                                      omittedHidden: Int = 0) throws -> W2DataExportReport {
        let (data, report) = try fullArchiveData(entries, db: db, omittedHidden: omittedHidden)
        try data.write(to: url, options: .atomic)
        return report
    }

    /// Writes the complete archive sealed with a passphrase (.ojenc).
    @discardableResult
    static func exportFullArchiveEncrypted(_ entries: [JournalEntry], to url: URL, passphrase: String, db: DatabaseManager,
                                           omittedHidden: Int = 0,
                                           iterations: UInt32 = PassphraseVault.defaultIterations) throws -> W2DataExportReport {
        let (data, report) = try fullArchiveData(entries, db: db, omittedHidden: omittedHidden)
        try PassphraseVault.seal(data, passphrase: passphrase, iterations: iterations).write(to: url, options: .atomic)
        return report
    }
}
