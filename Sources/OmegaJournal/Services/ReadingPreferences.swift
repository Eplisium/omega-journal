import Foundation
import SwiftUI
import AppKit
import OmegaJournalCore

/// Shared AppStorage keys for reading-view preferences (Settings writes, reader reads).
enum ReadingPreferences {
    static let maxWidthKey = "readingMaxWidth"
    static let fontDesignKey = "readingFontDesign"
    static let defaultMaxWidth: Double = 760
    /// Show the entry's first image attachment as a cover above the title.
    static let showCoverKey = "readingShowCover"

    static let widthRange: ClosedRange<Double> = 520...1100
    /// Stored raw values for `fontDesignKey`.
    static let fontDesignOptions: [(raw: String, label: String)] = [
        ("default", "Sans"), ("serif", "Serif"), ("rounded", "Rounded"), ("monospaced", "Mono")
    ]

    /// Clamps a stored width into the supported range (bad/zero values → default).
    static func clampedWidth(_ value: Double) -> Double {
        guard value.isFinite, value > 0 else { return defaultMaxWidth }
        return min(max(value, widthRange.lowerBound), widthRange.upperBound)
    }

    /// Maps a stored raw value to a font design; unknown values fall back to default.
    static func fontDesign(from raw: String) -> Font.Design {
        switch raw {
        case "serif": .serif
        case "rounded": .rounded
        case "monospaced": .monospaced
        default: .default
        }
    }

    // MARK: Editor (focus / typewriter) preferences — persisted via @AppStorage (UserDefaults)

    static let editorFontKey = "editorFontChoice"
    static let editorLineHeightKey = "editorLineHeight"
    static let editorColumnWidthKey = "editorColumnWidth"
    static let editorTypewriterKey = "editorTypewriter"
    static let editorDimParagraphsKey = "editorDimParagraphs"
    static let editorDailyGoalRingKey = "editorShowGoalRing"

    /// NSFont for the editor body at `size` for a stored font choice.
    static func editorFont(_ choice: EditorFontChoice, size: CGFloat) -> NSFont {
        switch choice {
        case .system:
            return .systemFont(ofSize: size)
        case .serif:
            let base = NSFont.systemFont(ofSize: size)
            if let d = base.fontDescriptor.withDesign(.serif), let f = NSFont(descriptor: d, size: size) { return f }
            return NSFont(name: "Georgia", size: size) ?? base
        case .sans:
            return NSFont(name: "Helvetica Neue", size: size) ?? .systemFont(ofSize: size)
        case .mono:
            return .monospacedSystemFont(ofSize: size, weight: .regular)
        }
    }

    // MARK: Shared text column (reader and editor) — W2 editor

    /// One font family for reading and writing ("" = not chosen: each mode
    /// keeps its older per-mode setting).
    static let textFamilyKey = "textFamily"
    /// One line width for reading and writing ("" = not chosen).
    static let lineWidthKey = "textLineWidth"

    /// Reader body font design: the shared family when chosen, else the
    /// older reader-only setting.
    static func readerDesign(family: String, legacy: String) -> Font.Design {
        W2EditTextFamily(rawValue: family)?.readerDesign ?? fontDesign(from: legacy)
    }

    /// Editor body font: the shared family when chosen, else the older
    /// editor-only setting.
    static func editorFontChoice(family: String, legacy: String) -> EditorFontChoice {
        W2EditTextFamily(rawValue: family)?.editorChoice ?? EditorFontChoice(rawValue: legacy) ?? .system
    }

    /// Width of the text itself (points) in the reader.
    static func readerTextWidth(lineWidth: String, legacyMaxWidth: Double) -> Double {
        if let w = W2EditLineWidth(rawValue: lineWidth) { return w.textWidth }
        return clampedWidth(legacyMaxWidth) - 2 * W2EditTextColumn.edgeInset
    }

    /// The reader frame (text + its side insets).
    static func readerFrameWidth(lineWidth: String, legacyMaxWidth: Double) -> Double {
        readerTextWidth(lineWidth: lineWidth, legacyMaxWidth: legacyMaxWidth) + 2 * W2EditTextColumn.edgeInset
    }

    /// Width of the text itself in the editor. A chosen shared width wins;
    /// else the editor's own column setting; else ("fill") the reader's
    /// width, so switching Read ↔ Edit keeps the text where it was.
    static func editorTextWidth(lineWidth: String, legacyColumn: Double, legacyMaxWidth: Double) -> Double {
        if let w = W2EditLineWidth(rawValue: lineWidth) { return w.textWidth }
        let col = WritingFocusLogic.clampedColumnWidth(legacyColumn)
        if col > 0 { return col }
        return readerTextWidth(lineWidth: "", legacyMaxWidth: legacyMaxWidth)
    }
}

/// Font family shared by the reader and the editor.
enum W2EditTextFamily: String, CaseIterable, Identifiable, Sendable {
    case newYork, sans, mono
    var id: String { rawValue }

    var label: String {
        switch self {
        case .newYork: "New York (serif)"
        case .sans: "System sans"
        case .mono: "Mono"
        }
    }

    var readerDesign: Font.Design {
        switch self {
        case .newYork: .serif
        case .sans: .default
        case .mono: .monospaced
        }
    }

    var editorChoice: EditorFontChoice {
        switch self {
        case .newYork: .serif
        case .sans: .system
        case .mono: .mono
        }
    }
}

/// Line width shared by the reader and the editor (width of the text).
enum W2EditLineWidth: String, CaseIterable, Identifiable, Sendable {
    case narrow, medium, wide
    var id: String { rawValue }

    var label: String {
        switch self {
        case .narrow: "Narrow"
        case .medium: "Medium"
        case .wide: "Wide"
        }
    }

    var textWidth: Double {
        switch self {
        case .narrow: 560
        case .medium: 700
        case .wide: 860
        }
    }
}

/// Metrics both text columns use, so Read ↔ Edit doesn't move the text.
enum W2EditTextColumn {
    /// Points from the column edge to the first glyph (title and body).
    static let edgeInset: Double = 30
    /// The reader's body size before scaling (`MarkdownRenderStyle.textScale`).
    static let readerBaseSize: Double = 16
    /// NSTextView line-fragment padding (default 5).
    static let lineFragmentPadding: Double = 5

    static func textScale(editorFontSize: Double) -> CGFloat {
        CGFloat(max(9, min(36, editorFontSize)) / readerBaseSize)
    }
}
