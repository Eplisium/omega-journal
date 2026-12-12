import Foundation
import Testing
@testable import OmegaJournal

/// Shared metric tiles, eyebrows and section headers keep today's metrics.
/// Caps label literals, radius literals and raw tints in the views-owned
/// folders are SwiftLint custom rules (views_caps_literal, views_style_literal).
@Suite("Shared view components")
struct SharedComponentsTests {
    @Test("metric tile and eyebrow keep the pre-merge metrics")
    func metrics() {
        #expect(OmegaMetricTile.heroMinHeight == 78)
        #expect(OmegaEyebrow.tracking == 0.7)
    }

    @Test("radius tokens keep their values (literals and raw tints are SwiftLint errors in the views folders)")
    func tokensOnly() {
        #expect(OmegaTheme.Radius.appIcon(side: 72) == 18)
    }

    @Test("insights tints keep today's values")
    func tintValues() {
        // ThemeManager.shared needs NSApp, so check the palette value itself.
        let tints = ThemeManager.InsightsTints()
        #expect(tints.volume == .teal)
        #expect(tints.highlight == .pink)
    }
}
