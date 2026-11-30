import AppKit

// MARK: - TextKit 2 geometry and focus dimming

/// Engine-neutral text geometry for the editor. Prefers TextKit 2
/// (`textLayoutManager`); a view that is already on TextKit 1 uses its
/// layout manager. Never asks a TextKit 2 view for `layoutManager` —
/// that one read permanently swaps the view to TextKit 1 (contiguous
/// layout of the whole document).
@MainActor
enum W2EditTextKit {
    static func textRange(_ range: NSRange, in tlm: NSTextLayoutManager) -> NSTextRange? {
        guard let tcm = tlm.textContentManager else { return nil }
        let start = tcm.documentRange.location
        guard let from = tcm.location(start, offsetBy: range.location),
              let to = tcm.location(from, offsetBy: range.length) else { return nil }
        return NSTextRange(location: from, end: to)
    }

    /// Bounding rect of `characterRange` in text-container coordinates (an
    /// empty range gives the caret's line box). nil when nothing is laid out.
    static func boundingRect(in tv: NSTextView, characterRange: NSRange) -> CGRect? {
        let length = (tv.string as NSString).length
        let loc = min(max(characterRange.location, 0), length)
        let clamped = NSRange(location: loc, length: min(characterRange.length, length - loc))
        if let tlm = tv.textLayoutManager {
            guard let range = textRange(clamped, in: tlm) else { return nil }
            tlm.ensureLayout(for: range)
            var union: CGRect?
            let type: NSTextLayoutManager.SegmentType = clamped.length == 0 ? .selection : .standard
            tlm.enumerateTextSegments(in: range, type: type, options: []) { _, frame, _, _ in
                union = union.map { $0.union(frame) } ?? frame
                return true
            }
            return union
        }
        guard let lm = tv.layoutManager, let tc = tv.textContainer else { return nil }
        let glyphs = lm.glyphRange(forCharacterRange: clamped, actualCharacterRange: nil)
        return lm.boundingRect(forGlyphRange: glyphs, in: tc)
    }

    static func clearDimming(in tv: NSTextView) {
        if let tlm = tv.textLayoutManager {
            guard let doc = tlm.textContentManager?.documentRange else { return }
            tlm.removeRenderingAttribute(.foregroundColor, for: doc)
            return
        }
        let full = NSRange(location: 0, length: (tv.string as NSString).length)
        tv.layoutManager?.removeTemporaryAttribute(.foregroundColor, forCharacterRange: full)
    }

    static func dim(_ ranges: [NSRange], color: NSColor, in tv: NSTextView) {
        if let tlm = tv.textLayoutManager {
            for r in ranges {
                guard let range = textRange(r, in: tlm) else { continue }
                tlm.addRenderingAttribute(.foregroundColor, value: color, for: range)
            }
            return
        }
        guard let lm = tv.layoutManager else { return }
        for r in ranges { lm.addTemporaryAttribute(.foregroundColor, value: color, forCharacterRange: r) }
    }

    /// Whether `tv` still runs on TextKit 2 (tests; never touches `layoutManager`).
    static func usesTextKit2(_ tv: NSTextView) -> Bool { tv.textLayoutManager != nil }
}

extension OmegaTextView {
    /// If AppKit (or a system service) ever forces this view onto TextKit 1,
    /// keep long documents responsive: lay out only what is visible.
    func installTextKit1FallbackHook() {
        NotificationCenter.default.addObserver(self, selector: #selector(w2editDidSwitchToTextKit1(_:)),
                                               name: NSTextView.didSwitchToNSLayoutManagerNotification, object: self)
    }

    @objc func w2editDidSwitchToTextKit1(_ note: Notification) {
        layoutManager?.allowsNonContiguousLayout = true
    }
}
