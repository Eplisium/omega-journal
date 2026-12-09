import Foundation
import NaturalLanguage

// MARK: - On-device text analysis (NaturalLanguage only — nothing leaves the Mac)

public struct KeywordCount: Equatable, Sendable {
    public let word: String
    public let count: Int
}

public enum TextInsights {
    /// Common words that survive lemmatisation but carry no theme.
    static let stopwords: Set<String> = [
        "the", "and", "but", "for", "with", "that", "this", "have", "has", "had", "was", "were", "are", "been",
        "just", "like", "got", "get", "going", "went", "today", "really", "very", "much", "some", "will", "would",
        "could", "should", "about", "into", "from", "they", "them", "their", "then", "than", "when", "what",
        "which", "while", "also", "feel", "felt", "still", "even", "over", "back", "make", "made", "thing",
        "things", "didn", "don", "isn", "wasn", "can", "not", "you", "your", "our", "out", "all", "one", "day",
        "time", "lot", "bit", "little", "know", "think", "want", "need", "way"
    ]

    /// Top nouns/names/verbs-as-lemmas across the given bodies, by frequency.
    /// Uses NLTagger lexical classes + lemmas; falls back to simple tokenising.
    public static func topKeywords(in texts: [String], limit: Int = 20, minLength: Int = 4) -> [KeywordCount] {
        var counts: [String: Int] = [:]
        let tagger = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        for text in texts { countKeywords(in: text, minLength: minLength, tagger: tagger, into: &counts) }
        return ranked(counts, limit: limit)
    }

    /// NLTagger sentiment of a text in -1…1 (nil when empty or unscored).
    public static func sentiment(of text: String) -> Double? {
        sentiment(of: text, tagger: NLTagger(tagSchemes: [.sentimentScore]))
    }

    /// Keywords and tone of a set of entries, in one pass.
    public struct ThemeSummary: Equatable, Sendable {
        public var keywords: [KeywordCount] = []
        /// -1…1 average sentiment, nil when nothing could be scored.
        public var averageSentiment: Double?
        public var positiveEntries = 0
        public var negativeEntries = 0
        /// Entries that got a sentiment score.
        public var analyzedEntries = 0

        public init() {}
    }

    /// The same numbers as `topKeywords` + `sentiment` per text, with one
    /// tagger pair for the whole batch (a tagger per entry was most of the
    /// cost). `isCancelled` is asked before every text, so a caller that no
    /// longer wants the answer (the period changed) stops the work; a
    /// cancelled run returns nil.
    public static func themeSummary(of texts: [String], keywordLimit: Int = 24, minLength: Int = 4,
                                    isCancelled: () -> Bool = { false }) -> ThemeSummary? {
        var counts: [String: Int] = [:]
        var scores: [Double] = []
        let lexical = NLTagger(tagSchemes: [.lexicalClass, .lemma])
        let tone = NLTagger(tagSchemes: [.sentimentScore])
        for text in texts {
            if isCancelled() { return nil }
            countKeywords(in: text, minLength: minLength, tagger: lexical, into: &counts)
            if let score = sentiment(of: text, tagger: tone) { scores.append(score) }
        }
        var summary = ThemeSummary()
        summary.keywords = ranked(counts, limit: keywordLimit)
        summary.analyzedEntries = scores.count
        summary.averageSentiment = scores.isEmpty ? nil : scores.reduce(0, +) / Double(scores.count)
        summary.positiveEntries = scores.filter { band($0) == .positive }.count
        summary.negativeEntries = scores.filter { band($0) == .negative }.count
        return summary
    }

    private static func ranked(_ counts: [String: Int], limit: Int) -> [KeywordCount] {
        counts.map { KeywordCount(word: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.word < $1.word }
            .prefix(limit).map { $0 }
    }

    private static func countKeywords(in text: String, minLength: Int, tagger: NLTagger, into counts: inout [String: Int]) {
        guard !text.isEmpty else { return }
        let sample = String(text.prefix(20_000))
        tagger.string = sample
        tagger.enumerateTags(in: sample.startIndex..<sample.endIndex, unit: .word, scheme: .lexicalClass,
                             options: [.omitWhitespace, .omitPunctuation, .omitOther, .joinNames]) { tag, range in
            guard let tag, tag == .noun || tag == .personalName || tag == .placeName || tag == .organizationName else { return true }
            let surface = String(sample[range])
            var word = surface.lowercased()
            if let lemma = tagger.tag(at: range.lowerBound, unit: .word, scheme: .lemma).0?.rawValue, !lemma.isEmpty {
                word = lemma.lowercased()
            }
            guard word.count >= minLength, !stopwords.contains(word),
                  word.rangeOfCharacter(from: .letters) != nil else { return true }
            counts[word, default: 0] += 1
            return true
        }
    }

    private static func sentiment(of text: String, tagger: NLTagger) -> Double? {
        let sample = String(text.prefix(6_000)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sample.isEmpty else { return nil }
        tagger.string = sample
        let (tag, _) = tagger.tag(at: sample.startIndex, unit: .paragraph, scheme: .sentimentScore)
        guard let raw = tag?.rawValue, let v = Double(raw) else { return nil }
        return max(-1, min(1, v))
    }

    public enum SentimentBand: String, Sendable { case negative, neutral, positive }

    public static func band(_ score: Double) -> SentimentBand {
        score <= -0.25 ? .negative : (score >= 0.25 ? .positive : .neutral)
    }
}
