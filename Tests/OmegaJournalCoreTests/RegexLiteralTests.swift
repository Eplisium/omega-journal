import Foundation
import Testing
import OmegaJournalCore

@Suite("Regex literals")
struct RegexLiteralTests {
    @Test("compiled(_:) builds the same regex as the throwing initializer")
    func compiledMatchesThrowingInit() throws {
        let pattern = #"\[\[([^\[\]\n]+?)\]\]"#
        let text = "see [[Morning pages]] and [[Walks]]"
        let range = NSRange(text.startIndex..., in: text)
        let compiled = NSRegularExpression.compiled(pattern)
        let reference = try NSRegularExpression(pattern: pattern)
        #expect(compiled.pattern == reference.pattern)
        #expect(compiled.numberOfMatches(in: text, range: range) == 2)
        #expect(compiled.matches(in: text, range: range).map(\.range)
                == reference.matches(in: text, range: range).map(\.range))
    }

    @Test("options are passed through")
    func optionsPassThrough() {
        let regex = NSRegularExpression.compiled("^title$", options: [.caseInsensitive, .anchorsMatchLines])
        #expect(regex.options == [.caseInsensitive, .anchorsMatchLines])
        let text = "x\nTITLE\ny"
        #expect(regex.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)) == 1)
    }
}
