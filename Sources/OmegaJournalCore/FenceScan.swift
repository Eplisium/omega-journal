import Foundation

// MARK: - Incremental fence tracking

/// Helpers that let the editor skip the whole-document code-fence scan for
/// plain prose edits.
public enum FenceScan {
    /// Backticks and tildes are the only characters a fence is made of.
    public static func hasFenceCharacter(_ text: String) -> Bool {
        text.utf8.contains { $0 == 0x60 || $0 == 0x7E }
    }

    /// Code ranges after replacing `oldLength` UTF-16 units at `location`
    /// with `newLength`, or nil when the edit touches a range boundary.
    public static func shift(_ ranges: [NSRange], editAt location: Int, oldLength: Int,
                             newLength: Int) -> [NSRange]? {
        let delta = newLength - oldLength
        let editEnd = location + oldLength
        var out: [NSRange] = []
        out.reserveCapacity(ranges.count)
        for r in ranges {
            if NSMaxRange(r) <= location {
                out.append(r)
            } else if r.location >= editEnd {
                out.append(NSRange(location: r.location + delta, length: r.length))
            } else if location > r.location && editEnd < NSMaxRange(r) {
                out.append(NSRange(location: r.location, length: r.length + delta))
            } else {
                return nil
            }
        }
        return out
    }
}
