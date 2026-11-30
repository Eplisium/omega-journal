import Foundation

// MARK: - Type-select (pure)

/// Finder/List-style type-select for the sidebar: typing letters jumps to the
/// first destination whose name starts with them. Keys typed within
/// `timeout` of each other build one prefix ("th" → This Week); after a pause
/// the prefix restarts. Pressing the same letter again cycles through the
/// destinations that start with it.
public struct W2BrowseTypeSelect: Sendable {
    public static let timeout: TimeInterval = 1.0

    public private(set) var buffer = ""
    private var lastKeyTime: TimeInterval = -.infinity

    public init() {}

    /// Feeds one typed string at `time` (seconds, any monotonic clock) and
    /// returns the index in `titles` to select, or nil for no match.
    public mutating func type(_ text: String, at time: TimeInterval, titles: [String], current: Int?) -> Int? {
        let typed = Self.normalize(text)
        guard !typed.isEmpty, !titles.isEmpty else { return nil }
        if time - lastKeyTime > Self.timeout { buffer = "" }
        lastKeyTime = time
        // Same letter again ("t", "t") cycles instead of searching "tt".
        let repeating = !buffer.isEmpty && Set(buffer + typed).count == 1
        buffer += typed
        let prefix = repeating ? typed : buffer
        let names = titles.map(Self.normalize)
        let count = names.count
        // A growing prefix may stay on the current row; a cycle moves past it.
        let start = current.map { repeating ? $0 + 1 : $0 } ?? 0
        for offset in 0..<count {
            let i = (start + offset) % count
            if names[i].hasPrefix(prefix) { return i }
        }
        return nil
    }

    /// Lowercased, diacritics folded, leading "#" (tags) dropped.
    static func normalize(_ s: String) -> String {
        var out = s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
        while out.hasPrefix("#") { out.removeFirst() }
        return out
    }
}
