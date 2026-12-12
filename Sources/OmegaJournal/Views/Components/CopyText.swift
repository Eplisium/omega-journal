import SwiftUI

// MARK: - Component copy (localisation phase 0)
//
// Shared components (section headers, empty states, chips, settings rows,
// Insights cards…) take their display copy as `CopyText` instead of `String`:
//
// • A string LITERAL — plain or interpolated — becomes a `LocalizedStringKey`,
//   exactly like `Text("…")`, so a future String Catalog can translate it.
//   Interpolated values are format arguments: user data inside a literal
//   (`"#\(tag)"`) is still drawn as typed, never parsed as Markdown.
// • A `String` VALUE (tag, notebook, entry names, computed copy) goes through
//   each component's `@_disfavoredOverload` generic `StringProtocol` init and
//   renders with `Text(verbatim:)`, so "**x** [y](z)" in a tag name stays
//   literal. (The overload must be generic, like `Text`'s: a disfavoured
//   non-generic `String` init still wins over the key for labelled literals.)
// • To mix the two in one call, pass `.verbatim(value)` for the user-data part.
//
// English output is unchanged: no catalog ships yet (phase 1), so a key
// renders as its own text. Rules for literals passed as keys:
// • no Markdown markers (`*` `_` `` ` `` `~` `[text](url)`) and no bare URLs
//   (a key auto-links them);
// • interpolate numbers as `String(n)`: a key formats an `Int` with grouping
//   ("1,500") and a `Double` with `%lf` ("3.500000"), unlike `"\(n)"` in a String.

nonisolated struct CopyText: Equatable, ExpressibleByStringInterpolation {
    enum Source: Equatable {
        /// Literal app copy: looked up as a localisation key.
        case key(LocalizedStringKey)
        /// Runtime text shown exactly as given.
        case verbatim(String)
    }

    let source: Source

    init(_ key: LocalizedStringKey) { source = .key(key) }

    init(stringLiteral value: String) { source = .key(LocalizedStringKey(stringLiteral: value)) }

    init(stringInterpolation: LocalizedStringKey.StringInterpolation) {
        source = .key(LocalizedStringKey(stringInterpolation: stringInterpolation))
    }

    /// User data or other runtime text, never localised or Markdown-parsed.
    static func verbatim(_ string: String) -> CopyText { CopyText(source: .verbatim(string)) }

    private init(source: Source) { self.source = source }

    var text: Text {
        switch source {
        case .key(let key): Text(key)
        case .verbatim(let string): Text(verbatim: string)
        }
    }

    var isVerbatim: Bool {
        if case .verbatim = source { return true }
        return false
    }
}

extension Optional where Wrapped == String {
    /// `String?` → `CopyText?` for the components' verbatim overloads.
    nonisolated var verbatimCopy: CopyText? { map(CopyText.verbatim) }
}
