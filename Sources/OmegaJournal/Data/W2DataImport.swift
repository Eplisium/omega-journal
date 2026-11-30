import Foundation
import OmegaJournalCore

// MARK: - Honest imports (archive JSON / .ojenc, Markdown)

/// What an import actually did. Counts only what landed: an attachment that
/// failed to save or decode, or an archive row this journal couldn't take, is
/// reported instead of being counted as imported.
nonisolated struct W2DataImportReport: Equatable {
    var added = 0
    var alreadyPresent = 0
    var attachmentsAdded = 0
    var attachmentsFailed = 0
    var revisionsAdded = 0
    var archive = W2DataArchiveRestoreReport()
    /// Non-nil when nothing was imported (unreadable file, rolled back…).
    var failure: String?

    var otherItemsAdded: Int { archive.inserted + archive.settingsAdded + archive.tagColorsApplied }
    var hasProblems: Bool { failure != nil || attachmentsFailed > 0 || archive.failed > 0 }

    var summary: String {
        if let failure { return failure }
        var head: String
        if added == 0 && otherItemsAdded == 0 {
            head = "Nothing new to import (\(alreadyPresent) already in your journal)"
        } else {
            head = "Imported \(added) \(added == 1 ? "entry" : "entries")"
            if otherItemsAdded > 0 {
                head += " and \(otherItemsAdded) other \(otherItemsAdded == 1 ? "item" : "items") (notebooks, templates, check-ins, settings)"
            }
            if alreadyPresent > 0 { head += ", skipped \(alreadyPresent) already present" }
        }
        var problems: [String] = []
        if attachmentsFailed > 0 {
            problems.append("\(attachmentsFailed) \(attachmentsFailed == 1 ? "attachment" : "attachments") couldn't be saved")
        }
        if archive.failed > 0 {
            problems.append("\(archive.failed) other \(archive.failed == 1 ? "item" : "items") couldn't be restored")
        }
        if !problems.isEmpty { head += " — " + problems.joined(separator: ", ") }
        return head
    }
}

extension JournalViewModel {
    /// Reads and imports a JSON export (`importJSON(from:)` with an honest report).
    @discardableResult
    func importArchiveFile(_ url: URL, toast: Bool = true) -> W2DataImportReport {
        guard let data = try? Data(contentsOf: url) else {
            var report = W2DataImportReport()
            report.failure = "Import failed: couldn't read “\(url.lastPathComponent)”."
            if toast { showToast(report.summary, isError: true) }
            return report
        }
        return importArchive(data: data, toast: toast)
    }

    /// Imports a JSON export held in memory: entries (with attachments and
    /// version history) and, for v7 files, the archive section. Entries and
    /// archive rows land in one transaction — a failure leaves the journal
    /// untouched. Existing ids and local rows/settings are never overwritten,
    /// so importing the same file twice adds nothing the second time.
    @discardableResult
    func importArchive(data: Data, toast: Bool = true) -> W2DataImportReport {
        var report = W2DataImportReport()
        func finish() -> W2DataImportReport {
            if toast { showToast(report.summary, isError: report.hasProblems) }
            return report
        }
        let export: ExportManager.JSONExport
        do {
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            export = try decoder.decode(ExportManager.JSONExport.self, from: data)
        } catch {
            report.failure = "Import failed: \(error.localizedDescription)"
            return finish()
        }
        guard let stored = allStoredEntries() else {
            report.failure = "Import aborted: couldn't read the existing journal safely"
            return finish()
        }
        flushBeforeImmediateMutation()
        var knownIDs = Set(stored.map(\.id))
        var pendingAttachments: [(id: String, items: [ExportManager.DecodedAttachment])] = []
        var archiveReport = W2DataArchiveRestoreReport()
        var added = 0, skipped = 0, revisions = 0, undecodable = 0
        let committed = db.inTransaction {
            // Notebooks, templates, metrics and habits first: entries and
            // check-in values refer to them.
            if let archive = export.archive { archiveReport = db.restoreArchiveTables(archive) }
            for je in export.entries {
                guard knownIDs.insert(je.id).inserted else { skipped += 1; continue }
                var entry = JournalEntry(
                    id: je.id, title: ImportParsers.normalizeNewlines(je.title), body: ImportParsers.normalizeNewlines(je.body),
                    mood: Mood(rawValue: je.mood) ?? .neutral,
                    tags: OmegaCore.normalizeTags(je.tags),
                    createdAt: je.createdAt, updatedAt: je.updatedAt,
                    isPinned: je.isPinned, isFavorite: je.isFavorite,
                    isArchived: je.isArchived ?? false,
                    deletedAt: je.deletedAt,
                    isHidden: je.isHidden ?? false,
                    attachments: []
                )
                entry.journalId = db.ensureJournal(id: je.journalId, name: je.journalName)
                guard db.saveEntry(entry) else { db.flagTransactionFailure(); continue }
                added += 1
                let atts = ExportManager.decodeAttachments(je)
                undecodable += (je.attachments?.count ?? 0) - atts.count
                if !atts.isEmpty { pendingAttachments.append((je.id, atts)) }
                for r in je.revisions ?? [] {
                    // A revision that can't be stored fails the whole import (rolled back)
                    // rather than silently dropping history the file carried.
                    if db.importRevision(entryId: je.id, title: r.title, body: ImportParsers.normalizeNewlines(r.body),
                                         createdAt: r.createdAt, isAuto: r.isAuto ?? true) {
                        revisions += 1
                    } else {
                        db.flagTransactionFailure()
                    }
                }
            }
            if let archive = export.archive { archiveReport.tagColorsApplied = db.restoreArchiveTagColors(archive) }
        }
        guard committed else {
            reload()
            report.failure = "Import failed and was rolled back — no entries were added"
            return finish()
        }
        report.added = added
        report.alreadyPresent = skipped
        report.revisionsAdded = revisions
        report.archive = archiveReport
        report.attachmentsFailed = undecodable
        // Attachment files are written only after the entries committed; each
        // one that doesn't land is counted, never silently dropped.
        for (id, items) in pendingAttachments {
            for a in items {
                if db.saveAttachment(entryId: id, data: a.data, filename: a.filename, mimeType: a.mimeType) != nil {
                    report.attachmentsAdded += 1
                } else {
                    report.attachmentsFailed += 1
                }
            }
        }
        if report.otherItemsAdded > 0 {
            loadOrganizationState()
            loadTemplates()
        }
        // Bulk change: the next Spotlight pass rebuilds instead of diffing.
        if report.added > 0 { spotlight.invalidate() }
        reload()
        return finish()
    }

    /// Markdown import in ONE transaction: either every new file lands or none
    /// does (a failed commit is reported, not counted as added).
    @discardableResult
    func importMarkdownFiles(_ urls: [URL], toast: Bool = true) -> ImportReport {
        var report = ImportReport()
        guard let stored = allStoredEntries() else {
            if toast { showToast("Import aborted: couldn't read the existing journal safely", isError: true) }
            report.skipped = urls.map(\.lastPathComponent)
            return report
        }
        flushBeforeImmediateMutation()
        var keys = Set(stored.map { Self.dupKey(title: $0.title, createdAt: $0.createdAt) })
        let knownIds = Set(stored.map(\.id))
        var pending: [JournalEntry] = []
        for url in urls {
            guard let raw = try? String(contentsOf: url, encoding: .utf8) else {
                report.skipped.append(url.lastPathComponent)
                continue
            }
            let text = ImportParsers.normalizeNewlines(raw)
            let fallbackTitle = url.deletingPathExtension().lastPathComponent
            let fileDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
            var entry = JournalEntry.new()
            let fm = ImportParsers.splitFrontMatter(text)
            if !fm.fields.isEmpty || !fm.lists.isEmpty {
                let note = ImportParsers.parseMarkdownNote(text: text, fallbackTitle: fallbackTitle, fallbackDate: fileDate)
                if let sid = note.sourceId, knownIds.contains(sid) { report.duplicates += 1; continue }
                entry.title = note.title
                entry.body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
                entry.tags = OmegaCore.normalizeTags(note.tags + ["imported"])
                entry.createdAt = note.createdAt
                entry.updatedAt = max(note.updatedAt, note.createdAt)
                entry.isFavorite = note.isFavorite
                entry.mood = note.mood.flatMap(Mood.init(rawValue:)) ?? .neutral
            } else {
                let parsed = Self.parseMarkdownImport(text: text, fallbackTitle: fallbackTitle)
                entry.title = parsed.title
                entry.body = parsed.body
                entry.tags = OmegaCore.normalizeTags(["imported"])
                entry.createdAt = fileDate
                entry.updatedAt = fileDate
            }
            guard keys.insert(Self.dupKey(title: entry.title, createdAt: entry.createdAt)).inserted else {
                report.duplicates += 1
                continue
            }
            pending.append(entry)
        }
        let committed = pending.isEmpty || db.inTransaction {
            for entry in pending where !db.saveEntry(entry) { db.flagTransactionFailure() }
        }
        reload()
        guard committed else {
            if toast { showToast("Import failed and was rolled back — no markdown files were added", isError: true) }
            report.skipped.append(contentsOf: pending.map(\.title))
            return report
        }
        report.added = pending.count
        if report.added > 0 { spotlight.invalidate() }
        if toast {
            var parts: [String] = []
            parts.append(report.added == 0 ? "No markdown files imported" : "Imported \(report.added) markdown \(report.added == 1 ? "file" : "files")")
            if report.duplicates > 0 { parts.append("\(report.duplicates) already imported") }
            if !report.skipped.isEmpty {
                let names = report.skipped.prefix(3).joined(separator: ", ")
                parts.append("\(report.skipped.count) unreadable (\(names)\(report.skipped.count > 3 ? "…" : ""))")
            }
            showToast(parts.joined(separator: " · "), isError: !report.skipped.isEmpty)
        }
        return report
    }
}
