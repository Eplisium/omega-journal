import Foundation
import OmegaJournalCore

extension JournalViewModel {
    /// Titles offered by `[[` autocomplete. Same gating as wiki-link resolution: trashed entries
    /// never appear and hidden entries' titles only while the session is unlocked (`linkableEntries`).
    func linkCandidateTitles(excluding id: String? = nil) -> [String] {
        let pool = linkableEntries.filter { $0.id != id }
        var seen = Set<String>()
        return pool.sorted { $0.updatedAt > $1.updatedAt }.compactMap { e in
            let t = e.title.trimmingCharacters(in: .whitespacesAndNewlines)
            return (!t.isEmpty && seen.insert(t.lowercased()).inserted) ? t : nil
        }
    }
}
