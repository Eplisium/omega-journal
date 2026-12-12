import Foundation
import Testing
@testable import OmegaJournal
import OmegaJournalCore

@Suite("W1UI: app-wide text size")
struct W1UITextSizeTests {
    @Test("Default leaves every base size unchanged; meta stays at 11 pt")
    func defaultIsIdentity() {
        for base in [11.0, 12, 13, 15, 17, 22, 32] {
            #expect(TextSizeScale.standard.scaled(base) == base)
        }
        #expect(TextSizeScale.standard.scaled(11) >= 11)
    }

    @Test("sizes grow monotonically from Small to Extra large")
    func monotonic() {
        let order: [TextSizeScale] = [.small, .standard, .large, .extraLarge]
        #expect(TextSizeScale.allCases == order)
        for base in [12.0, 13, 15, 17, 22, 32] {
            let sizes = order.map { $0.scaled(base) }
            #expect(sizes == sizes.sorted(), "\(base): \(sizes)")
            #expect(sizes.first! < sizes.last!)
        }
    }

    @Test("exact mapping, rounded to half points")
    func mapping() {
        #expect(TextSizeScale.large.scaled(13) == 14.5)      // 14.56
        #expect(TextSizeScale.extraLarge.scaled(13) == 16.5) // 16.25 → 16.5
        #expect(TextSizeScale.small.scaled(15) == 14)        // 13.8
        #expect(TextSizeScale.extraLarge.scaled(32) == 40)
        for size in TextSizeScale.allCases {
            for base in [11.0, 12, 13, 15, 17, 22, 32] {
                let v = size.scaled(base)
                #expect((v * 2).rounded() == v * 2)
            }
        }
    }

    @Test("no size ever drops text below 11 pt")
    func floor() {
        for size in TextSizeScale.allCases {
            #expect(size.scaled(11) >= 11)
            #expect(size.scaled(12) >= 11)
        }
        #expect(TextSizeScale.small.scaled(11) == 11)
    }

    @Test("editor size follows the editor control, scaled by the app size")
    func editor() {
        #expect(TextSizeScale.standard.editorPointSize(base: 15) == 15)
        #expect(TextSizeScale.large.editorPointSize(base: 15) == 17)       // 16.8
        #expect(TextSizeScale.extraLarge.editorPointSize(base: 22) == 27.5)
        #expect(TextSizeScale.small.editorPointSize(base: 13) == 12)       // 11.96
    }

    @Test("stored values round-trip; unknown or missing falls back to Default")
    func storage() {
        for size in TextSizeScale.allCases {
            #expect(TextSizeScale.from(stored: size.rawValue) == size)
        }
        #expect(TextSizeScale.from(stored: nil) == .standard)
        #expect(TextSizeScale.from(stored: "huge") == .standard)
        #expect(Set(TextSizeScale.allCases.map(\.label)).count == TextSizeScale.allCases.count)
        #expect(TextSizeScale.standard.label == "Default")
    }

    @Test("TextSizeSettings persists to its own defaults and scales points")
    @MainActor
    func liveSettings() throws {
        let suite = "W1UITextSize-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = TextSizeSettings(defaults: defaults)
        #expect(settings.size == .standard)
        #expect(settings.points(13) == 13)
        settings.set(.large)
        #expect(defaults.string(forKey: TextSizeScale.storageKey) == "large")
        #expect(settings.points(13) == 14.5)
        #expect(TextSizeSettings(defaults: defaults).size == .large)
    }
}
