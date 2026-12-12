import SwiftUI
import OmegaJournalCore

// MARK: - Reader styling (shared with the editor's preview)

extension MarkdownRenderStyle {
    /// The reader's markdown styling: theme colours, the shared font family
    /// and the editor's text size. The editor's Split/Preview pane uses the
    /// same factory, so the preview looks like the reader and both hit
    /// `W2EditReaderCache` with the same key shape.
    @MainActor
    static func reader(interactiveTasks: Bool, resolvedLinkTitles: Set<String>?, editorFontSize: Double,
                       textFamily: String, legacyFontDesign: String,
                       theme: ThemeManager = .shared) -> MarkdownRenderStyle {
        MarkdownRenderStyle(
            linkColor: theme.accentColor, codeColor: theme.accentColor,
            mutedColor: theme.secondaryTextColor, interactiveTasks: interactiveTasks,
            resolvedLinkTitles: resolvedLinkTitles,
            fontDesign: ReadingPreferences.readerDesign(family: textFamily, legacy: legacyFontDesign),
            textScale: ReadingTextColumn.textScale(editorFontSize: editorFontSize))
    }
}
