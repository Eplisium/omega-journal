import Foundation
import OmegaJournalCore

extension JournalEntry {
    /// One-line list/card preview that keeps block boundaries (headings lead
    /// their first block, paragraphs and items are separated by " · ", tasks
    /// read ○/✓). Browse, Today and On This Day use this; `preview` (Data)
    /// is switched to the same Core function by the integration patch.
    var rowPreview: String { MarkdownPlainPreview.entryPreview(body: body) }
}
