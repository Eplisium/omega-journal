import SwiftUI
@testable import OmegaJournal

/// Renderer tests read what ships: `MarkdownRenderer.renderSegments`, the path
/// `MarkdownBodyView` draws (ReadView and the split preview). Text segments are
/// joined with "\n" in document order; table segments are skipped (they are a
/// real `Grid`, covered by the segment tests).
nonisolated enum RenderedMarkdown {
    static func attributed(_ markdown: String, style: MarkdownRenderStyle = .default) -> AttributedString {
        var out = AttributedString()
        var first = true
        for segment in MarkdownRenderer.renderSegments(markdown, style: style) {
            guard case .text(_, let attr) = segment else { continue }
            if !first { out.append(AttributedString("\n")) }
            first = false
            out.append(attr)
        }
        return out
    }

    static func text(_ markdown: String, style: MarkdownRenderStyle = .default) -> String {
        String(attributed(markdown, style: style).characters)
    }
}
