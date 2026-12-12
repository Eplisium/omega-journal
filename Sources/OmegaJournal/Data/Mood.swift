import Foundation
import OmegaJournalCore
import SwiftUI

// MARK: - Mood

nonisolated enum Mood: Int, CaseIterable, Identifiable, Codable {
    case awful = 1, bad = 2, neutral = 3, good = 4, great = 5
    var id: Int { rawValue }

    var label: String {
        switch self {
        case .awful: "Awful"; case .bad: "Bad"; case .neutral: "Neutral"
        case .good: "Good"; case .great: "Great"
        }
    }
    /// Same face as `face` (one `UIMoodGlyph` table): 😞 🙁 😐 🙂 😄.
    var emoji: String { UIMoodGlyph.face(forLevel: rawValue) }
    var icon: String {
        switch self {
        case .awful: "cloud.heavyrain"; case .bad: "cloud.drizzle"; case .neutral: "cloud"
        case .good: "sun.max"; case .great: "sparkles"
        }
    }
    var color: Color {
        switch self {
        case .awful: Color(red: 0.85, green: 0.35, blue: 0.35)
        case .bad: Color(red: 0.90, green: 0.60, blue: 0.30)
        case .neutral: Color(red: 0.55, green: 0.55, blue: 0.60)
        case .good: Color(red: 0.30, green: 0.75, blue: 0.55)
        case .great: Color(red: 0.20, green: 0.60, blue: 0.90)
        }
    }
}

// MARK: - Chart Data

nonisolated struct MoodPoint: Identifiable, Equatable, Sendable {
    let date: Date
    let avg: Double
    var id: Date { date }
}

nonisolated struct MoodCount: Identifiable, Equatable, Sendable {
    let mood: Mood
    let count: Int
    var id: Int { mood.rawValue }
}

nonisolated struct WordPoint: Identifiable, Equatable, Sendable {
    let date: Date
    let words: Int
    var id: Date { date }
}

nonisolated struct WeekdayCount: Identifiable, Equatable, Sendable {
    let weekday: Int
    let symbol: String
    let count: Int
    var id: Int { weekday }
}
