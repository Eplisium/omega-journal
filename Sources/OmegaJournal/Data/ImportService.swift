import Foundation
import OmegaJournalCore

// MARK: - Import sources (Day One JSON, Apple Journal, Obsidian / notes folders)
//
// Reading and parsing each source into pending entries — no view model, no
// UI. `ImportPipeline` writes them; the view model's import glue
// (JournalViewModel+Import.swift) adds pickers, confirmations and toasts.

enum ImportSources {
    /// What an Apple Journal import would do, shown before anything is written.
    nonisolated struct AppleJournalImportPreview: Equatable {
        var total = 0
        var new = 0
        var duplicates = 0
        var attachments = 0
        var unreadable = 0

        /// "12 entries (3 already in your journal) with 20 photos and videos."
        var summary: String {
            var s = "\(total) \(total == 1 ? "entry" : "entries")"
            if duplicates > 0 { s += " (\(duplicates) already in your journal)" }
            if attachments > 0 { s += " with \(attachments) \(attachments == 1 ? "photo or recording" : "photos and recordings")" }
            if unreadable > 0 { s += "; \(unreadable) page\(unreadable == 1 ? "" : "s") couldn't be read" }
            return s + "."
        }
    }

    /// Opens an Apple Journal export: the `AppleJournalEntries` folder, the
    /// folder that contains it, its `Entries` folder, or the `.zip` Finder makes
    /// from it. nil = not an Apple Journal export.
    nonisolated static func openAppleJournalExport(at url: URL) -> (layout: AppleJournalLayout, read: (String) -> Data?)? {
        let fm = FileManager.default
        var isDir: ObjCBool = false
        guard fm.fileExists(atPath: url.path, isDirectory: &isDir) else { return nil }
        if !isDir.boolValue {
            guard let data = try? Data(contentsOf: url, options: .alwaysMapped),
                  let zip = try? AppleJournalZipReader(data: data) else { return nil }
            let files = zip.filesByName
            guard let layout = AppleJournalImport.layout(paths: Array(files.keys)) else { return nil }
            return (layout, { path in files[path].flatMap { try? zip.contents(of: $0) } })
        }
        // Picked the `Entries` folder itself: read from its parent.
        var root = url.standardizedFileURL
        if root.lastPathComponent.lowercased() == "entries" { root = root.deletingLastPathComponent() }
        let rootReal = root.resolvingSymlinksInPath().path
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .isSymbolicLinkKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var paths: [String] = []
        for case let file as URL in walker {
            let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard values?.isRegularFile == true, values?.isSymbolicLink != true else { continue }
            let p = file.standardizedFileURL.resolvingSymlinksInPath().path
            guard p.hasPrefix(rootReal + "/") else { continue }
            paths.append(String(p.dropFirst(rootReal.count + 1)))
            if paths.count > 200_000 { break }
        }
        guard let layout = AppleJournalImport.layout(paths: paths) else { return nil }
        let known = Set(paths)
        return (layout, { path in
            // Only files the walk found under the chosen folder are ever read.
            guard known.contains(path) else { return nil }
            return try? Data(contentsOf: URL(fileURLWithPath: rootReal).appendingPathComponent(path))
        })
    }

    /// Counts what an Apple Journal import would add. Nothing is written.
    static func appleJournalPreview(_ result: AppleJournalImportResult, stored: [JournalEntry]) -> AppleJournalImportPreview {
        var ids = Set(stored.map(\.id))
        var keys = Set(stored.map { ImportPipeline.dupKey(title: $0.title, createdAt: $0.createdAt) })
        var p = AppleJournalImportPreview(total: result.entries.count, unreadable: result.skipped)
        for r in result.entries {
            let id = r.sourceId.flatMap(ImportPipeline.adoptableId)
            let key = ImportPipeline.dupKey(title: ImportParsers.normalizeNewlines(r.title), createdAt: r.createdAt)
            if let id, ids.contains(id) { p.duplicates += 1; continue }
            guard keys.insert(key).inserted else { p.duplicates += 1; continue }
            if let id { ids.insert(id) }
            p.new += 1
            p.attachments += r.attachmentPaths.count
        }
        return p
    }

    /// An Apple Journal export's records as pending entries (ids adopted
    /// from the export; files read from it after the commit).
    static func appleJournalItems(_ result: AppleJournalImportResult,
                                  read: @escaping (String) -> Data?) -> [PendingImport] {
        result.entries.map { r in
            let files = r.attachmentPaths.map { path in
                let name = DatabaseManager.sanitizedAttachmentFilename((path as NSString).lastPathComponent)
                return PendingImportAttachment(name: name, load: { read(path) })
            }
            return ImportPipeline.pending(from: r, extraTag: AppleJournalImport.tag, adoptSourceIds: true, attachments: files)
        }
    }

    /// Records parsed from an import folder, with attachment paths relative to
    /// `attachmentRoot` (paths that escape it are dropped).
    static func items(_ records: [ImportedEntry], attachmentRoot: URL?, extraTag: String) -> [PendingImport] {
        records.map { r in
            var files: [PendingImportAttachment] = []
            if let root = attachmentRoot, !r.attachmentPaths.isEmpty {
                files = ImportPipeline.containedAttachmentFiles(r.attachmentPaths, root: root).map { f in
                    PendingImportAttachment(name: f.name, load: { try? Data(contentsOf: f.url) })
                }
            }
            return ImportPipeline.pending(from: r, extraTag: extraTag, adoptSourceIds: false, attachments: files)
        }
    }

    // MARK: Day One

    enum DayOneRead {
        case failure(String)
        /// `root` is the export folder photos are read from (nil = text only);
        /// `photosSkipped` = the entries had photos but no folder was granted.
        case records([ImportedEntry], root: URL?, photosSkipped: Bool, unreadable: Int)
    }

    /// Day One "Export → JSON" — either the `.json` file or the unzipped folder
    /// containing it (photos are read from the sibling `photos/` directory).
    /// In the App Sandbox picking only the `.json` grants that one file, so
    /// when entries list photos `askForPhotoFolder` (given the folder to start
    /// in) is asked for the export folder; nil imports the text only.
    static func readDayOne(from url: URL, isSandboxed: Bool, canReadPhotosFolder: (URL) -> Bool,
                           askForPhotoFolder: ((URL) -> URL?)?) -> DayOneRead {
        let fm = FileManager.default
        var jsonURL = url
        var isDir: ObjCBool = false
        let pickedFolder = fm.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
        if pickedFolder {
            let found = (try? fm.contentsOfDirectory(at: url, includingPropertiesForKeys: nil))?
                .filter { $0.pathExtension.lowercased() == "json" }
                .sorted { $0.lastPathComponent < $1.lastPathComponent }
                .first
            guard let found else { return .failure("No Day One JSON file found in that folder") }
            jsonURL = found
        }
        let result: ImportParsers.DayOneResult
        do {
            result = try ImportParsers.parseDayOneJSON(Data(contentsOf: jsonURL))
        } catch is ImportParsers.ImportParseError {
            return .failure("Day One import failed: that file isn't a Day One JSON export")
        } catch {
            return .failure("Day One import failed: the file couldn't be read as a Day One export")
        }

        // Shape check on every photo name from the JSON before anything touches the disk.
        var records = result.entries.map { r -> ImportedEntry in
            var r = r
            r.attachmentPaths = MASSandboxDayOneImport.sanitizedPhotoPaths(r.attachmentPaths)
            return r
        }
        let referencesPhotos = records.contains { !$0.attachmentPaths.isEmpty }
        var root: URL?
        var photosSkipped = false
        switch MASSandboxDayOneImport.photoAccess(selection: pickedFolder ? url : jsonURL,
                                                  selectionIsDirectory: pickedFolder,
                                                  referencesPhotos: referencesPhotos,
                                                  isSandboxed: isSandboxed,
                                                  canReadPhotosFolder: canReadPhotosFolder) {
        case .useRoot(let r): root = r
        case .noPhotosNeeded: root = nil
        case .askForFolder(let suggested):
            if let picked = askForPhotoFolder?(suggested) {
                let photos = picked.appendingPathComponent(MASSandboxDayOneImport.photosFolderName, isDirectory: true)
                var sub: ObjCBool = false
                let hasPhotos = fm.fileExists(atPath: photos.path, isDirectory: &sub) && sub.boolValue
                root = MASSandboxDayOneImport.exportRoot(forPickedFolder: picked, hasPhotosSubfolder: hasPhotos)
            }
            photosSkipped = root == nil
        }
        // Containment: each photo must really live inside `<root>/photos`.
        if let root {
            for i in records.indices {
                records[i].attachmentPaths = records[i].attachmentPaths.filter {
                    MASSandboxDayOneImport.containedPhotoFile($0, root: root) != nil
                }
            }
        } else {
            for i in records.indices { records[i].attachmentPaths = [] }
        }
        return .records(records, root: root, photosSkipped: photosSkipped, unreadable: result.skipped)
    }

    // MARK: Notes folders

    /// Recursively reads `.md`/`.markdown`/`.txt` files (Obsidian vault or any
    /// notes folder). Hidden folders (`.obsidian`, `.trash`) are skipped.
    /// Front matter supplies title/date/tags/mood; Omega's own front-matter
    /// `attachments:` and Obsidian `![[embeds]]` become attachment paths.
    /// nil = the folder can't be read; `skipped` lists unreadable files.
    static func readNotesFolder(_ root: URL) -> (records: [ImportedEntry], skipped: [String])? {
        let fm = FileManager.default
        guard let walker = fm.enumerator(at: root, includingPropertiesForKeys: [.isRegularFileKey, .creationDateKey, .contentModificationDateKey],
                                         options: [.skipsHiddenFiles, .skipsPackageDescendants]) else { return nil }
        var records: [ImportedEntry] = []
        var skipped: [String] = []
        let attachExts: Set<String> = ["png", "jpg", "jpeg", "gif", "heic", "webp", "pdf"]
        var siblingFiles: [String: URL] = [:]
        var notes: [URL] = []
        for case let url as URL in walker {
            let ext = url.pathExtension.lowercased()
            if ["md", "markdown", "txt"].contains(ext) { notes.append(url) }
            else if attachExts.contains(ext) { siblingFiles[url.lastPathComponent] = url }
        }
        for url in notes.sorted(by: { $0.path < $1.path }) {
            guard let text = try? String(contentsOf: url, encoding: .utf8) else { skipped.append(url.lastPathComponent); continue }
            let values = try? url.resourceValues(forKeys: [.creationDateKey, .contentModificationDateKey])
            let date = values?.creationDate ?? values?.contentModificationDate ?? Date()
            let stem = url.deletingPathExtension().lastPathComponent
            var record = url.pathExtension.lowercased() == "txt"
                ? ImportParsers.parsePlainText(text: text, fallbackTitle: stem, fallbackDate: date)
                : ImportParsers.parseMarkdownNote(text: text, fallbackTitle: stem, fallbackDate: date)
            if record.updatedAt < record.createdAt { record.updatedAt = record.createdAt }
            let relRoot = root.standardizedFileURL.path
            // Front-matter `attachments:` (Omega's markdown-folder export) are relative to the
            // note. Re-root them, and point the body's relative links back at the stored files.
            var paths: [String] = []
            var linkNames: [String: String] = [:]
            let notePath = url.standardizedFileURL.path
            if notePath.hasPrefix(relRoot + "/") {
                let noteDir = (String(notePath.dropFirst(relRoot.count + 1)) as NSString).deletingLastPathComponent
                for p in record.attachmentPaths {
                    let rel = noteDir.isEmpty ? p : (noteDir as NSString).appendingPathComponent(p)
                    guard let file = ImportPipeline.containedAttachmentFiles([rel], root: root).first else { continue }
                    paths.append(rel)
                    linkNames[p] = file.name
                }
            }
            record.body = ExportFormats.restoreAttachmentLinks(record.body, names: linkNames)
            // Obsidian embeds: ![[image.png]] — attach the referenced file when found in the vault.
            let embeds = ImportPipeline.obsidianEmbeds(in: record.body)
            paths += embeds.compactMap { name in
                guard let f = siblingFiles[name] else { return nil }
                let p = f.standardizedFileURL.path
                return p.hasPrefix(relRoot + "/") ? String(p.dropFirst(relRoot.count + 1)) : nil
            }
            record.attachmentPaths = paths
            record.body = record.body.replacingOccurrences(of: "!\\[\\[[^\\]]+\\]\\]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            records.append(record)
        }
        return (records, skipped)
    }
}
