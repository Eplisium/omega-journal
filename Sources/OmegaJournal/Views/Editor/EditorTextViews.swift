import SwiftUI
import OmegaJournalCore

// MARK: - Views that follow the editor's text

// `EditorView.body` never reads the text, the counts or the save state, so a
// keystroke re-renders only these small views.

/// Runs `onChange` after every change of the editor text (typing or a
/// replace): the editor's autosave hook, as the old `.onChange(of: bodyRevision)`.
struct EditorTextChangeObserver: View {
    let model: EditorTextModel
    let onChange: () -> Void

    var body: some View {
        Color.clear
            .frame(width: 0, height: 0)
            .accessibilityHidden(true)
            .onChange(of: model.revision) { _, _ in onChange() }
    }
}

/// The writing footer, reading the live counts and the save indicator.
struct EditorFooterHost: View {
    let model: EditorTextModel
    let vm: JournalViewModel
    let selectionWords: Int
    let attachmentCount: Int
    let sessionStart: Date
    let sessionStartWords: Int
    let otherWordsToday: Int
    let countsTowardToday: Bool
    let sprint: WritingSprint?
    let assistOffered: Bool
    /// Starts a sprint from the current word count.
    let onStartSprint: (_ minutes: Int, _ words: Int) -> Void
    let onStopSprint: () -> Void
    let onGoDeeper: () -> Void

    static func readingTime(words: Int) -> String {
        // Empty drafts contribute no fictional minutes (matches JournalEntry).
        let m = OmegaCore.readingMinutes(forWordCount: words)
        return m == 1 ? "1 min read" : "\(m) min read"
    }

    var body: some View {
        let words = model.wordCount
        let target = GoalManager.shared.goals.first { $0.type == .dailyWords }?.target ?? 0
        let ring = WritingSessionMath.goalRing(otherWordsToday: otherWordsToday,
                                               liveEntryWords: countsTowardToday ? words : 0, target: target)
        let offersGoDeeper = assistOffered && words >= AssistEntryPoint.goDeeperMinimumWords
        WritingFooterView(
            wordCount: words, charCount: model.charCount, selectionWords: selectionWords,
            readingTime: Self.readingTime(words: words), attachmentCount: attachmentCount,
            sessionStart: sessionStart, sessionStartWords: sessionStartWords,
            ring: ring, sprint: sprint, sprintFinished: sprint?.isFinished(at: Date()) ?? false,
            isZen: vm.isZenMode, saveState: vm.saveState,
            onStartSprint: { minutes in onStartSprint(minutes, model.wordCount) },
            onStopSprint: onStopSprint,
            onRetrySave: { vm.retryFailedSaves() },
            onGoDeeper: offersGoDeeper ? onGoDeeper : nil)
    }
}

/// The preview pane, reading the debounced preview copy of the text.
struct EditorPreviewHost: View {
    let model: EditorTextModel
    let vm: JournalViewModel
    let title: String
    let attachments: [Attachment]
    let isHidden: Bool

    var body: some View {
        EditorPreviewPane(vm: vm, title: title, markdown: model.previewText, attachments: attachments,
                          isHidden: isHidden,
                          onResizeImage: { line, width in
                              if let updated = ImageRefs.resizing(body: model.text, lineIndex: line, width: width) {
                                  model.replace(updated)
                              }
                          })
        .equatable()
    }
}

/// "Write something…" over an empty body (re-renders only on the empty edge).
struct EditorPlaceholder<Content: View>: View {
    let model: EditorTextModel
    @ViewBuilder let content: () -> Content

    var body: some View {
        if model.isEmpty { content() }
    }
}
