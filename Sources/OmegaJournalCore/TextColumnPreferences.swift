import Foundation

// MARK: - Shared text column (reader and editor), pure
//
// The SwiftUI `Font.Design` mapping (`ReadingTextFamily.readerDesign`) stays in
// the app target (Services/ReadingPreferences.swift).

/// Font family shared by the reader and the editor.
public enum ReadingTextFamily: String, CaseIterable, Identifiable, Sendable {
    case newYork, sans, mono
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .newYork: "New York (serif)"
        case .sans: "System sans"
        case .mono: "Mono"
        }
    }

    public var editorChoice: EditorFontChoice {
        switch self {
        case .newYork: .serif
        case .sans: .system
        case .mono: .mono
        }
    }
}

/// Line width shared by the reader and the editor (width of the text).
public enum ReadingLineWidth: String, CaseIterable, Identifiable, Sendable {
    case narrow, medium, wide
    public var id: String { rawValue }

    public var label: String {
        switch self {
        case .narrow: "Narrow"
        case .medium: "Medium"
        case .wide: "Wide"
        }
    }

    public var textWidth: Double {
        switch self {
        case .narrow: 560
        case .medium: 700
        case .wide: 860
        }
    }
}

/// Metrics both text columns use, so Read ↔ Edit doesn't move the text.
public enum ReadingTextColumn {
    /// Points from the column edge to the first glyph (title and body).
    public static let edgeInset: Double = 30
    /// The reader's body size before scaling (`MarkdownRenderStyle.textScale`).
    public static let readerBaseSize: Double = 16
    /// NSTextView line-fragment padding (default 5).
    public static let lineFragmentPadding: Double = 5

    public static func textScale(editorFontSize: Double) -> CGFloat {
        CGFloat(max(9, min(36, editorFontSize)) / readerBaseSize)
    }
}
