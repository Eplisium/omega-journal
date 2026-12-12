import Foundation

/// English singular/plural choice for counted copy ("1 entry", "3 entries").
///
/// One place for the ~100 `n == 1 ? "entry" : "entries"` ternaries, so a later
/// localisation phase can swap this for String Catalog plural variations
/// without hunting call sites. Output is byte-identical to the ternaries it
/// replaced: exactly `1` is singular; 0, negatives and everything else plural.
/// The count is printed with `String(n)` (no digit grouping), like `"\(n)"`.
public nonisolated enum Plural {
    /// The noun (or phrase) alone: `word(1, "day") == "day"`, `word(2, "day") == "days"`.
    /// `plural` defaults to `singular + "s"`; pass it for irregular forms
    /// (`word(n, "entry", "entries")`, `word(n, "file was", "files were")`).
    public static func word<N: BinaryInteger>(_ n: N, _ singular: String, _ plural: String? = nil) -> String {
        n == 1 ? singular : (plural ?? singular + "s")
    }

    /// Count and noun: `count(1, "word") == "1 word"`, `count(1204, "word") == "1204 words"`.
    public static func count<N: BinaryInteger>(_ n: N, _ singular: String, _ plural: String? = nil) -> String {
        "\(n) \(word(n, singular, plural))"
    }
}
