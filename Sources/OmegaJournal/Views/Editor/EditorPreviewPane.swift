import SwiftUI
import OmegaJournalCore

/// The editor's Split / Preview pane. Renders the debounced body with the
/// reader's styling and `[[link]]` resolution, through the reader's render
/// cache. Equatable on what it shows, so a keystroke (which re-renders
/// EditorView but not the debounced text) skips it.
struct EditorPreviewPane: View, Equatable {
    let vm: JournalViewModel
    let title: String
    /// Debounced copy of the body (`EditorView.previewText`).
    let markdown: String
    let attachments: [Attachment]
    let isHidden: Bool
    /// (source line, new width) for the inline image resize menu.
    let onResizeImage: (Int, Int?) -> Void

    @AppStorage(ReadingPreferences.fontDesignKey) private var readingFontDesign = "default"
    @AppStorage(ReadingPreferences.textFamilyKey) private var textFamilyRaw = ""
    private let theme = ThemeManager.shared

    /// Body evaluations (tests).
    static var evaluations = 0

    nonisolated static func == (a: Self, b: Self) -> Bool {
        MainActor.assumeIsolated {
            a.vm === b.vm && a.title == b.title && a.markdown == b.markdown && a.attachments == b.attachments
                && a.isHidden == b.isHidden
        }
    }

    var body: some View {
        let _ = Self.evaluations += 1
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if !title.isEmpty {
                    Text(title)
                        .font(OmegaTheme.font(.title, .bold, design: .serif))
                        .foregroundStyle(theme.titleTextColor)
                }
                if markdown.isEmpty {
                    Text("Nothing to preview yet.")
                        .font(OmegaTheme.font(.body))
                        .foregroundStyle(theme.secondaryTextColor)
                } else {
                    let link = W2EditReaderCache.linkableTitles(vm)
                    MarkdownBodyView(markdown: markdown,
                                     style: .reader(interactiveTasks: false, resolvedLinkTitles: link.titles,
                                                    editorFontSize: vm.editorFontSize, textFamily: textFamilyRaw,
                                                    legacyFontDesign: readingFontDesign),
                                     textColor: theme.bodyTextColor,
                                     attachments: attachments, db: vm.db, isHidden: isHidden,
                                     onResizeImage: onResizeImage,
                                     titlesGeneration: link.generation)
                }
            }
            .padding(.horizontal, 22)
            .padding(.vertical, 20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .scrollContentBackground(.hidden)
        .background(theme.cardColor.opacity(0.18))
    }
}
