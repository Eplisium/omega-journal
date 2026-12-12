import Foundation
import Testing
@testable import OmegaJournal

/// Shared metric tiles, eyebrows and section headers keep today's metrics,
/// and caps labels are upper-cased for display, not typed in caps.
@Suite("Shared view components")
struct SharedComponentsTests {
    @Test("metric tile and eyebrow keep the pre-merge metrics")
    func metrics() {
        #expect(OmegaMetricTile.heroMinHeight == 78)
        #expect(OmegaEyebrow.tracking == 0.7)
    }

    @Test("no all-caps label literals in the views-owned folders")
    func noCapsLiterals() throws {
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OmegaJournal/Views", isDirectory: true)
        // Text("TODAY'S GOALS"), section("SMART FOLDERS") … : three or more
        // capitals, optional spaces/apostrophes, nothing lower-case.
        let pattern = #"(Text|OmegaEyebrow|section|disclosureSection)\("[A-Z][A-Z' ]{2,}"[,)]"#
        var offenders: [String] = []
        for folder in ["Browse", "Calendar", "Insights", "Today", "Settings", "Ask", "Map", "Components"] {
            let dir = views.appendingPathComponent(folder, isDirectory: true)
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                if text.range(of: pattern, options: .regularExpression) != nil { offenders.append(url.lastPathComponent) }
            }
        }
        #expect(offenders.isEmpty, "caps literals in \(offenders) — use OmegaEyebrow with a sentence-case string")
    }

    @Test("radius literals and raw system tints are gone from the views-owned folders")
    func tokensOnly() throws {
        #expect(OmegaTheme.Radius.appIcon(side: 72) == 18)
        let views = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/OmegaJournal/Views", isDirectory: true)
        let patterns = [#"cornerRadius: *[0-9]"#, #"[ (]\.(teal|pink|green)\b"#, #"Color\.(teal|pink|green)\b"#]
        var offenders: [String] = []
        for folder in ["Browse", "Calendar", "Insights", "Today", "Settings", "Ask", "Components"] {
            let dir = views.appendingPathComponent(folder, isDirectory: true)
            guard let files = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: nil) else { continue }
            for case let url as URL in files where url.pathExtension == "swift" {
                let text = try String(contentsOf: url, encoding: .utf8)
                for pattern in patterns where text.range(of: pattern, options: .regularExpression) != nil {
                    offenders.append("\(url.lastPathComponent): \(pattern)")
                }
            }
        }
        #expect(offenders.isEmpty, "use OmegaTheme.Radius / theme colours: \(offenders)")
    }

    @Test("insights tints keep today's values")
    func tintValues() {
        // ThemeManager.shared needs NSApp, so check the palette value itself.
        let tints = ThemeManager.InsightsTints()
        #expect(tints.volume == .teal)
        #expect(tints.highlight == .pink)
    }
}
