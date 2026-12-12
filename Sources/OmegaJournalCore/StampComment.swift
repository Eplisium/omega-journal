import Foundation

// MARK: - Stamp comment grammar (pure)
//
// One parser for the trailing `<!-- stamp: key=value; key=value -->` comment that
// carries an entry's place, weather and coordinates. `EntryStampCodec` (raw `geo=`)
// and `PlaceStampCodec` (typed coordinate) are typed views over these fields, so the
// regex, the percent encoding and the `\n\n` separator rule live in one place.

/// One `key=value` pair of a stamp comment. `value` is exactly as written in the
/// comment (still percent-encoded for `loc`/`wx`).
public struct StampField: Equatable, Sendable {
    public let key: String
    public let value: String
    public init(key: String, value: String) { self.key = key; self.value = value }
}

public enum StampComment {
    /// Optional blank-line separator, the comment, then only whitespace to the end.
    static let tailRegex = try? NSRegularExpression(pattern: #"(?:\r?\n\r?\n)?<!--\s*stamp:\s*([^>]*?)\s*-->\s*$"#)

    /// Characters kept as-is in a `loc`/`wx` value; everything else is percent-encoded
    /// (`;`, `=`, `-` and `>` can never break the comment).
    static let allowed: CharacterSet = {
        var c = CharacterSet.alphanumerics
        c.insert(charactersIn: " ,.°+_()'/")
        return c
    }()

    /// Percent-encodes a free-text value (`loc`, `wx`).
    public static func encode(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: allowed) ?? "" }

    /// Decodes a free-text value; malformed escapes give "".
    public static func decode(_ s: String) -> String { s.removingPercentEncoding ?? "" }

    /// Splits a trailing stamp comment off `body`: its fields in written order (later
    /// duplicates win when a caller folds them) and the text before it. nil = no stamp.
    public static func split(_ body: String) -> (fields: [StampField], rest: String)? {
        guard body.contains("<!--"), let tailRegex else { return nil }
        let ns = body as NSString
        guard let m = tailRegex.firstMatch(in: body, range: NSRange(location: 0, length: ns.length)) else { return nil }
        var fields: [StampField] = []
        for part in ns.substring(with: m.range(at: 1)).components(separatedBy: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces)
            guard let eq = kv.firstIndex(of: "=") else { continue }
            fields.append(StampField(key: String(kv[..<eq]), value: String(kv[kv.index(after: eq)...])))
        }
        return (fields, ns.substring(to: m.range.location))
    }

    /// `rest` with a stamp comment holding `fields` (values already encoded) appended
    /// after a blank line. No fields → `rest` unchanged; an empty `rest` → the comment alone.
    public static func join(fields: [StampField], rest: String) -> String {
        guard !fields.isEmpty else { return rest }
        let comment = "<!-- stamp: " + fields.map { $0.key + "=" + $0.value }.joined(separator: "; ") + " -->"
        return rest.isEmpty ? comment : rest + "\n\n" + comment
    }

    /// The `loc` / `wx` fields shared by both typed codecs (trimmed, encoded, empty skipped).
    static func textFields(location: String, weather: String) -> [StampField] {
        var out: [StampField] = []
        let loc = location.trimmingCharacters(in: .whitespacesAndNewlines)
        let wx = weather.trimmingCharacters(in: .whitespacesAndNewlines)
        if !loc.isEmpty { out.append(StampField(key: "loc", value: encode(loc))) }
        if !wx.isEmpty { out.append(StampField(key: "wx", value: encode(wx))) }
        return out
    }
}

/// A typed codec over the stamp comment (`EntryStampCodec`, `PlaceStampCodec`).
public protocol StampCodec {
    associatedtype Stamp
    static func split(_ body: String) -> (stamp: Stamp?, rest: String)
    static func join(stamp: Stamp?, rest: String) -> String
}

extension EntryStampCodec: StampCodec {}
extension PlaceStampCodec: StampCodec {}

public enum StampTail {
    /// `body` with `block` added as a new paragraph at the end of the text, before a
    /// trailing stamp, which stays the last line. Trailing whitespace of the text is
    /// dropped first; empty text gives just `block`. The stamp is re-written by `codec`
    /// (`PlaceStampCodec` normalises coordinates, `EntryStampCodec` keeps them raw).
    /// Callers keep their own guards (empty addition, block already present).
    public static func appendingParagraph<C: StampCodec>(_ block: String, to body: String, codec: C.Type) -> String {
        let (stamp, rest) = codec.split(body)
        let trimmed = rest.replacingOccurrences(of: "\\s+$", with: "", options: .regularExpression)
        return codec.join(stamp: stamp, rest: trimmed.isEmpty ? block : trimmed + "\n\n" + block)
    }
}
