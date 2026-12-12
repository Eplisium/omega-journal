import Foundation
import OmegaJournalCore

// MARK: - Import pipeline (no view model)
//
// Every importer (JSON/.ojenc archives, Markdown files, Day One, Apple
// Journal, notes folders) parses its source into `PendingImport`s and hands
// them to `ImportPipeline.run`, which owns the shared steps: de-duplication
// against the whole stored journal, ONE transaction for entries, revisions
// and archive rows (rolled back as a whole), then attachment files written
// after the commit, each one counted — loaded, saved or failed — in a single
// report type (`JournalImportReport`). The view model only adds the glue:
// flush, reload, toast, Spotlight.

/// One file to attach to an imported entry, read only after the entries commit
/// (so a large export is never held in memory at once).
struct PendingImportAttachment {
    let name: String
    let mimeType: String
    let load: () -> Data?

    init(name: String, mimeType: String? = nil, load: @escaping () -> Data?) {
        self.name = name
        self.mimeType = mimeType ?? ImportPipeline.mimeType(forExtension: (name as NSString).pathExtension)
        self.load = load
    }
}

/// One entry an importer wants to add.
struct PendingImport {
    var entry: JournalEntry
    /// Ids that mean "already here" when the journal (or this batch) has them.
    var knownIds: [String] = []
    /// Ids this entry claims for the rest of the batch once it is added.
    var claimsIds: [String] = []
    /// Title + time key for de-duplication (nil = ids only).
    var titleKey: String?
    /// Notebook to file it in, created when missing (archive imports).
    var journal: (id: String?, name: String?)?
    var attachments: [PendingImportAttachment] = []
    var revisions: [ExportManager.JSONRevision] = []
}

enum ImportPipeline {
    /// Why nothing was imported.
    nonisolated enum Failure: Equatable {
        case unreadableJournal
        case rolledBack

        var message: String {
            switch self {
            case .unreadableJournal: return "Import aborted: couldn't read the existing journal safely"
            case .rolledBack: return "Import failed and was rolled back — no entries were added"
            }
        }
    }

    /// Every stored entry, trashed included. nil when the read looks failed
    /// (row count disagrees with COUNT(*)): an unreadable journal must never
    /// be treated as an empty one and re-imported over.
    static func storedEntries(_ db: DatabaseManager) -> [JournalEntry]? {
        let stored = db.fetchAllEntriesForExport()
        let expected = db.entryCount(scope: .all) + db.entryCount(scope: .trashed)
        return stored.count == expected ? stored : nil
    }

    /// Title + creation time at WHOLE-second precision: text formats (markdown
    /// front matter, older exports) may round-trip timestamps without
    /// sub-second digits.
    nonisolated static func dupKey(title: String, createdAt: Date) -> String {
        "\(title)\u{1}\(Int(createdAt.timeIntervalSince1970.rounded(.down)))"
    }

    /// What the journal already holds, for de-duplication.
    struct Known {
        var ids: Set<String>
        var keys: Set<String>

        init(_ stored: [JournalEntry]) {
            ids = Set(stored.map(\.id))
            keys = Set(stored.map { ImportPipeline.dupKey(title: $0.title, createdAt: $0.createdAt) })
        }

        /// Claims `item` for this batch; false when it is a duplicate.
        mutating func admit(_ item: PendingImport) -> Bool {
            if item.knownIds.contains(where: ids.contains) { return false }
            if let key = item.titleKey, !keys.insert(key).inserted { return false }
            ids.formUnion(item.claimsIds)
            return true
        }
    }

    /// What a run did: the report, plus the entries it tried to add (all of
    /// them rolled back when `failure` is `.rolledBack`).
    struct Outcome {
        var report: JournalImportReport
        var attempted: [JournalEntry]
        var failure: Failure?
    }

    /// Imports `items` (and an archive section) into `db`. Duplicates are
    /// dropped first; entries, revisions and archive rows land in one
    /// transaction; attachments are written after it commits. On a rollback
    /// the report carries the failure and counts nothing as added.
    static func run(_ items: [PendingImport], into db: DatabaseManager, known stored: [JournalEntry],
                    archive: JournalArchive? = nil) -> Outcome {
        var known = Known(stored)
        var report = JournalImportReport()
        let fresh = items.filter { known.admit($0) }
        report.alreadyPresent = items.count - fresh.count
        let attempted = fresh.map(\.entry)
        guard !fresh.isEmpty || archive != nil else { return Outcome(report: report, attempted: [], failure: nil) }
        var archiveReport = JournalArchiveRestoreReport()
        var added: [PendingImport] = []
        var revisions = 0
        let committed = db.inTransaction {
            // Notebooks, templates, metrics and habits first: entries and
            // check-in values refer to them.
            if let archive { archiveReport = db.restoreArchiveTables(archive) }
            for item in fresh {
                var entry = item.entry
                if let journal = item.journal { entry.journalId = db.ensureJournal(id: journal.id, name: journal.name) }
                guard db.saveEntry(entry) else { db.flagTransactionFailure(); continue }
                added.append(item)
                for r in item.revisions {
                    // A revision that can't be stored fails the whole import
                    // rather than silently dropping history the file carried.
                    if db.importRevision(entryId: entry.id, title: r.title, body: ImportParsers.normalizeNewlines(r.body),
                                         createdAt: r.createdAt, isAuto: r.isAuto ?? true) {
                        revisions += 1
                    } else {
                        db.flagTransactionFailure()
                    }
                }
            }
            if let archive { archiveReport.tagColorsApplied = db.restoreArchiveTagColors(archive) }
        }
        guard committed else {
            var failed = JournalImportReport()
            failed.failure = Failure.rolledBack.message
            failed.alreadyPresent = report.alreadyPresent
            return Outcome(report: failed, attempted: attempted, failure: .rolledBack)
        }
        report.added = added.count
        report.revisionsAdded = revisions
        report.archive = archiveReport
        // Each attachment that doesn't land — unreadable source file, failed
        // decode, failed save — is counted, never silently dropped.
        for item in added {
            for file in item.attachments {
                if let data = file.load(),
                   db.saveAttachment(entryId: item.entry.id, data: data, filename: file.name, mimeType: file.mimeType) != nil {
                    report.attachmentsAdded += 1
                } else {
                    report.attachmentsFailed += 1
                }
            }
        }
        return Outcome(report: report, attempted: attempted, failure: nil)
    }

    // MARK: Builders (source record → pending entry)

    /// A parsed record (Day One, Apple Journal, notes folder) as a new,
    /// never-hidden entry. With `adoptSourceIds`, a canonical-UUID source id
    /// becomes the entry id, so a re-import recognises it exactly.
    static func pending(from r: ImportedEntry, extraTag: String, adoptSourceIds: Bool,
                        attachments: [PendingImportAttachment]) -> PendingImport {
        let title = ImportParsers.normalizeNewlines(r.title)
        let fresh = JournalEntry.new()
        let id = adoptSourceIds ? (r.sourceId.flatMap(adoptableId) ?? fresh.id) : fresh.id
        var entry = JournalEntry(id: id, title: title, body: ImportParsers.normalizeNewlines(r.body),
                                 mood: r.mood.flatMap(Mood.init(rawValue:)) ?? .neutral,
                                 tags: OmegaCore.normalizeTags(r.tags + [extraTag]),
                                 createdAt: r.createdAt, updatedAt: r.updatedAt,
                                 isPinned: false, isFavorite: r.isFavorite, isArchived: false,
                                 deletedAt: nil, isHidden: false, attachments: [])
        entry.journalId = fresh.journalId
        let source = r.sourceId.flatMap { $0.isEmpty ? nil : $0 }
        return PendingImport(entry: entry, knownIds: source.map { [$0] } ?? [], claimsIds: source.map { [$0] } ?? [],
                             titleKey: dupKey(title: title, createdAt: r.createdAt), attachments: attachments)
    }

    /// A JSON-export entry, kept as exported (hidden, archived, trashed,
    /// notebook, version history). Its id is the duplicate check. Attachment
    /// payloads are decoded one at a time after the commit; one that isn't
    /// valid base64 is counted as failed.
    static func pending(from je: ExportManager.JSONEntry) -> PendingImport {
        let entry = JournalEntry(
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
        let files = (je.attachments ?? []).map { a in
            PendingImportAttachment(name: a.filename, mimeType: a.mimeType, load: { Data(base64Encoded: a.dataBase64) })
        }
        return PendingImport(entry: entry, knownIds: [je.id], claimsIds: [je.id], titleKey: nil,
                             journal: (je.journalId, je.journalName), attachments: files, revisions: je.revisions ?? [])
    }

    /// One Markdown file as a new, never-hidden entry (front matter supplies
    /// title/date/tags/mood/id; otherwise a leading `# Heading` or the file
    /// name is the title). nil when the file can't be read as UTF-8.
    static func pending(fromMarkdownFile url: URL) -> PendingImport? {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let text = ImportParsers.normalizeNewlines(raw)
        let fallbackTitle = url.deletingPathExtension().lastPathComponent
        let fileDate = (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
        var entry = JournalEntry.new()
        var knownIds: [String] = []
        let fm = ImportParsers.splitFrontMatter(text)
        if !fm.fields.isEmpty || !fm.lists.isEmpty {
            let note = ImportParsers.parseMarkdownNote(text: text, fallbackTitle: fallbackTitle, fallbackDate: fileDate)
            if let sid = note.sourceId { knownIds = [sid] }
            entry.title = note.title
            entry.body = note.body.trimmingCharacters(in: .whitespacesAndNewlines)
            entry.tags = OmegaCore.normalizeTags(note.tags + ["imported"])
            entry.createdAt = note.createdAt
            entry.updatedAt = max(note.updatedAt, note.createdAt)
            entry.isFavorite = note.isFavorite
            entry.mood = note.mood.flatMap(Mood.init(rawValue:)) ?? .neutral
        } else {
            let parsed = OmegaCore.parseMarkdownImport(text: text, fallbackTitle: fallbackTitle)
            entry.title = parsed.title
            entry.body = parsed.body
            entry.tags = OmegaCore.normalizeTags(["imported"])
            entry.createdAt = fileDate
            entry.updatedAt = fileDate
        }
        entry.isHidden = false
        return PendingImport(entry: entry, knownIds: knownIds, titleKey: dupKey(title: entry.title, createdAt: entry.createdAt))
    }

    // MARK: Source helpers (pure)

    /// Only canonical UUID strings become entry ids.
    nonisolated static func adoptableId(_ sourceId: String) -> String? {
        UUID(uuidString: sourceId)?.uuidString
    }

    nonisolated static func mimeType(forExtension ext: String) -> String {
        switch ext.lowercased() {
        case "jpg", "jpeg": return "image/jpeg"
        case "png": return "image/png"
        case "gif": return "image/gif"
        case "heic": return "image/heic"
        case "webp": return "image/webp"
        case "pdf": return "application/pdf"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "mp4", "m4v": return "video/mp4"
        case "mov": return "video/quicktime"
        case "heif": return "image/heif"
        case "tif", "tiff": return "image/tiff"
        case "aac": return "audio/aac"
        case "wav": return "audio/wav"
        case "caf": return "audio/x-caf"
        default: return "application/octet-stream"
        }
    }

    /// Resolves import-file attachment paths (relative to `root`) to regular
    /// files that really live under `root` after standardizing and resolving
    /// symlinks. Anything that escapes (`../x`, absolute paths, symlinks
    /// pointing outside) is dropped. Returns the file to read plus the name to
    /// store it under.
    static func containedAttachmentFiles(_ paths: [String], root: URL) -> [(url: URL, name: String)] {
        let fm = FileManager.default
        let rootReal = root.standardizedFileURL.resolvingSymlinksInPath().path
        var seen = Set<String>()
        var out: [(url: URL, name: String)] = []
        for p in paths where !p.isEmpty && !p.hasPrefix("/") {
            let candidate = root.appendingPathComponent(p).standardizedFileURL
            let real = candidate.resolvingSymlinksInPath()
            var isDir: ObjCBool = false
            guard real.path.hasPrefix(rootReal + "/"),
                  fm.fileExists(atPath: real.path, isDirectory: &isDir), !isDir.boolValue,
                  seen.insert(real.path).inserted else { continue }
            out.append((real, DatabaseManager.sanitizedAttachmentFilename(candidate.lastPathComponent)))
        }
        return out
    }

    /// Obsidian embeds (`![[image.png]]`, `![[image.png|300]]`) → file names.
    nonisolated static func obsidianEmbeds(in body: String) -> [String] {
        guard let re = try? NSRegularExpression(pattern: "!\\[\\[([^\\]|]+)(?:\\|[^\\]]*)?\\]\\]") else { return [] }
        let ns = body as NSString
        return re.matches(in: body, range: NSRange(location: 0, length: ns.length)).map {
            (ns.substring(with: $0.range(at: 1)) as NSString).lastPathComponent
        }
    }
}
