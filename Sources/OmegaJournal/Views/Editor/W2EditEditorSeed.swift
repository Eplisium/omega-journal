import Foundation
import OmegaJournalCore

// MARK: - Editor seed (memoized per entry body)

/// What `EditorView.init` needs from an entry: the body split from its
/// place/weather stamp, and the word / character counts. SwiftUI re-runs
/// `init` on every parent render but keeps the first `@State` value, so
/// the split and the counts are memoized on (entry id, body) instead of
/// being recomputed (a full parse of the body) each time.
@MainActor
enum W2EditEditorSeed {
    struct Seed {
        let rest: String
        let stamp: EntryStamp?
        let words: Int
        let characters: Int
    }

    private static var last: (id: String, body: String, seed: Seed)?
    /// Seeds computed (tests).
    private(set) static var computeCount = 0

    static func seed(id: String, body: String) -> Seed {
        if let last, last.id == id, last.body == body { return last.seed }
        computeCount += 1
        let parts = EntryStampCodec.split(body)
        let seed = Seed(rest: parts.rest, stamp: parts.stamp, words: MarkdownLogic.wordCount(parts.rest),
                        characters: parts.rest.utf16.count)
        last = (id, body, seed)
        return seed
    }

    /// Bodies longer than this (UTF-16 units) count words on a short
    /// debounce instead of on every keystroke.
    static let liveCountLimit = 20_000
}
