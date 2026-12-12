import AppKit
import Foundation
import Testing
@testable import OmegaJournal
@testable import OmegaJournalCore

// App-side surfaces of the one "Untitled" rule. Every list row, reader header,
// calendar cell, Today/On This Day card, palette hit, toast, print/PDF heading
// and window title reads `JournalEntry.displayTitle`, so this pins that
// property plus the exports that write it. Stored titles are never rewritten.

@Suite("Entry title display (app surfaces)")
struct EntryTitleSurfaceTests {
    private func entry(_ title: String) -> JournalEntry {
        var e = JournalEntry.new()
        e.title = title
        e.body = "Body"
        return e
    }

    @Test("displayTitle uses the trim rule and leaves the stored title alone",
          arguments: [("", "Untitled"), ("   ", "Untitled"), ("\n\t", "Untitled"), ("Walk", "Walk"), (" Walk ", " Walk ")])
    func displayTitle(_ pair: (String, String)) {
        let e = entry(pair.0)
        #expect(e.displayTitle == pair.1)
        #expect(e.title == pair.0)
    }

    @Test("Markdown export heading", arguments: [("  ", "Untitled"), ("Walk", "Walk")])
    func markdownExport(_ pair: (String, String)) throws {
        let url = TestJournal.temporaryURL("title-md", pathExtension: "md")
        defer { try? FileManager.default.removeItem(at: url) }
        try ExportManager.exportMarkdown([entry(pair.0)], to: url)
        let md = try String(contentsOf: url, encoding: .utf8)
        #expect(md.contains("## \(pair.1)\n"))
    }

    @Test("print / PDF heading", arguments: [(" \n ", "Untitled"), ("Walk", "Walk")])
    func printHeading(_ pair: (String, String)) {
        let text = ExportManager.entryPrintContent(entry(pair.0), accent: .black).string
        #expect(text.hasPrefix("\(pair.1)\n"))
    }

    @Test("Markdown folder file names keep the old rule (whitespace title is not renamed)")
    func folderFileNamesUnchanged() {
        var e = entry("   ")
        e.createdAt = Date(timeIntervalSince1970: 1_790_000_000)
        let stem = ExportFormats.fileStem(ExportManager.exportable(e))
        #expect(!stem.contains("Untitled"))
        e.title = ""
        #expect(ExportFormats.fileStem(ExportManager.exportable(e)).hasSuffix(" Untitled"))
    }
}
