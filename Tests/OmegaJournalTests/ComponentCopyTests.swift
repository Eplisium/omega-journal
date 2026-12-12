import AppKit
import SwiftUI
import Testing
@testable import OmegaJournal

// Localisation phase 0a: shared components take literal copy as a
// LocalizedStringKey (`CopyText`) and runtime strings verbatim. English must
// look identical, and user data must never be parsed as Markdown.

@MainActor
private enum Pixels {
    /// Raw RGBA pixels of `view` drawn at a fixed size and scale (PNG bytes
    /// are not a stable comparison; the decoded pixels are).
    static func of<V: View>(_ view: V, width: CGFloat = 520) -> [UInt8] {
        let renderer = ImageRenderer(content: view.frame(width: width, alignment: .leading)
            .padding(4).background(Color.white).environment(\.locale, Locale(identifier: "en_US")))
        renderer.scale = 2
        guard let cg = renderer.cgImage else { return [] }
        var buffer = [UInt8](repeating: 0, count: cg.width * cg.height * 4)
        guard let context = CGContext(data: &buffer, width: cg.width, height: cg.height, bitsPerComponent: 8,
                                      bytesPerRow: cg.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: cg.width, height: cg.height))
        return [UInt8(truncatingIfNeeded: cg.width), UInt8(truncatingIfNeeded: cg.width >> 8),
                UInt8(truncatingIfNeeded: cg.height)] + buffer
    }

    static func text(_ text: Text) -> [UInt8] { of(text.font(.system(size: 14))) }
}

@Suite("Component copy: literal keys, verbatim user data")
@MainActor
struct ComponentCopyTests {
    /// User data that would change appearance if parsed as Markdown.
    static let markdownish = "**x** [y](z) _u_ `c`"

    init() { TestHost.prepare() }

    private func isKey(_ copy: CopyText?) -> Bool {
        guard let copy, case .key = copy.source else { return false }
        return true
    }

    private func verbatim(_ copy: CopyText?) -> String? {
        guard let copy, case .verbatim(let s) = copy.source else { return nil }
        return s
    }

    @Test("literals and interpolations become keys; .verbatim stays verbatim")
    func copyTextSources() {
        let n = 3
        let a: CopyText = "Plain"
        let b: CopyText = "\(n) entries"
        let c = CopyText.verbatim(Self.markdownish)
        #expect(isKey(a) && isKey(b))
        #expect(a == CopyText(LocalizedStringKey("Plain")))
        #expect(!a.isVerbatim && c.isVerbatim)
        #expect(verbatim(c) == Self.markdownish)
        #expect(String?.none.verbatimCopy == nil)
        #expect(verbatim(Optional("t").verbatimCopy) == "t")
    }

    @Test("a String variable picks the verbatim overload on every component; a literal picks the key",
          arguments: [2])
    func overloadResolution(days: Int) {
        let user = Self.markdownish
        let optionalUser: String? = Self.markdownish

        #expect(isKey(OmegaSectionHeader(title: "On this day", subtitle: "Nothing yet").title))
        #expect(isKey(OmegaSectionHeader(title: "On this day", subtitle: "Nothing yet").subtitle))
        #expect(verbatim(OmegaSectionHeader(title: user, subtitle: optionalUser).title) == user)
        #expect(verbatim(OmegaSectionHeader(title: user, subtitle: optionalUser).subtitle) == user)
        let mixed = OmegaSectionHeader(title: "Notebook", subtitle: .verbatim(user))
        #expect(isKey(mixed.title) && verbatim(mixed.subtitle) == user)

        #expect(isKey(OmegaEmptyState(systemImage: "map", title: "No tags yet", message: "Add tags").message))
        #expect(verbatim(OmegaEmptyState(systemImage: "map", title: user, message: optionalUser).title) == user)
        #expect(verbatim(OmegaEmptyState(systemImage: "map", title: user, actionTitle: optionalUser).actionTitle) == user)

        #expect(isKey(OmegaChip(title: "Tips").title))
        #expect(isKey(OmegaChip(title: "#\(user)").title), "interpolated literal stays a key")
        #expect(verbatim(OmegaChip(title: user).title) == user)
        #expect(verbatim(OmegaChip(title: user[...]).title) == user, "Substring hits the verbatim overload too")

        #expect(isKey(SettingsCard(title: "Goals", icon: "target", footnote: "Shown on Today") { EmptyView() }.footnote))
        let card = SettingsCard(title: .verbatim(user), icon: "target", footnote: "Shown on Today") { EmptyView() }
        #expect(verbatim(card.title) == user && isKey(card.footnote))
        #expect(verbatim(SettingsCard(title: user, icon: "target", footnote: optionalUser) { EmptyView() }.footnote) == user)

        #expect(isKey(SettingsRow(title: "Font", subtitle: "Reading and writing") { EmptyView() }.subtitle))
        #expect(verbatim(SettingsRow(title: user, subtitle: optionalUser) { EmptyView() }.subtitle) == user)
        let row = SettingsRow(title: "Journal location", subtitle: .verbatim(user)) { EmptyView() }
        #expect(isKey(row.title) && verbatim(row.subtitle) == user)

        #expect(isKey(SettingsValueRow(title: "Entries", value: "3").title))
        #expect(verbatim(SettingsValueRow(title: user, value: "3").title) == user)
        #expect(isKey(SettingsPillButton(title: "Markdown", icon: "doc") {}.title))
        #expect(verbatim(SettingsPillButton(title: user, icon: "doc") {}.title) == user)

        #expect(isKey(InsightSection(title: "Patterns", subtitle: "Small observations") { EmptyView() }.subtitle))
        #expect(verbatim(InsightSection(title: user, subtitle: user) { EmptyView() }.title) == user)
        #expect(isKey(PatternRow(icon: "flame", title: "Current streak", value: user, tint: .red).title))
        #expect(verbatim(PatternRow(icon: "flame", title: user, value: user, tint: .red).title) == user)

        #expect(isKey(OmegaMetricTile(value: "2", label: days == 1 ? "Writing day" : "Writing days",
                                      icon: "calendar", tint: .red).label))
        #expect(verbatim(OmegaMetricTile(value: "2", label: user, icon: "calendar", tint: .red).label) == user)

        #expect(isKey(ListToolbarLabel(icon: "bookmark", title: "Save").title))
        #expect(verbatim(ListToolbarLabel(icon: "bookmark", title: user).title) == user)
        #expect(isKey(PillActionButton(title: "Today", tooltip: "Jump to today") {}.title))
        #expect(verbatim(PillActionButton(title: user, tooltip: "t") {}.title) == user)
    }

    @Test("verbatim user data is drawn as typed, never as Markdown")
    func verbatimIsNotMarkdown() {
        let user = Self.markdownish
        let asTyped = Pixels.text(Text(verbatim: user))
        let parsed = Pixels.text(Text(LocalizedStringKey(user)))
        #expect(asTyped != parsed, "the sample must look different when parsed, or this test proves nothing")
        #expect(Pixels.text(CopyText.verbatim(user).text) == asTyped)

        // Component level: the String overload renders like an explicit .verbatim, not like a key.
        let viaString = Pixels.of(OmegaChip(title: user))
        #expect(viaString == Pixels.of(OmegaChip(title: .verbatim(user))))
        #expect(viaString != Pixels.of(OmegaChip(title: CopyText(LocalizedStringKey(user)))))
        let header = Pixels.of(OmegaSectionHeader(title: user, subtitle: user))
        #expect(header == Pixels.of(OmegaSectionHeader(title: .verbatim(user), subtitle: .verbatim(user))))
        #expect(header != Pixels.of(OmegaSectionHeader(title: CopyText(LocalizedStringKey(user)),
                                                       subtitle: CopyText(LocalizedStringKey(user)))))
        // Warm the SF Symbol first: its first draw can land after the snapshot under load.
        _ = Pixels.of(chartEmptyState(.verbatim(user), icon: "calendar"))
        let empty = Pixels.of(chartEmptyState(user, icon: "calendar"))
        #expect(empty == Pixels.of(chartEmptyState(.verbatim(user), icon: "calendar")))
    }

    @Test("user data interpolated into a literal key is still drawn as typed")
    func interpolatedUserDataIsNotMarkdown() {
        let tag = Self.markdownish
        let delta = "+1.5"
        #expect(Pixels.text(CopyText("#\(tag)").text) == Pixels.text(Text(verbatim: "#" + tag)))
        #expect(Pixels.text(CopyText("#\(tag)  \(delta)").text) == Pixels.text(Text(verbatim: "#\(tag)  \(delta)")))
        #expect(Pixels.text(CopyText("Using \(tag)'s default accent").text)
                == Pixels.text(Text(verbatim: "Using \(tag)'s default accent")))
    }

    @Test("English copy passed as keys looks exactly as before (no catalog, no Markdown in the literals)",
          arguments: [2])
    func keysRenderLikeTheOldVerbatimText(years: Int) {
        let count = 3
        // Literal copy from call sites, including the riskiest characters in use.
        let literals: [(CopyText, String)] = [
            ("Link entries with [[Entry title]] while writing and they'll appear here as a map of your thinking.",
             "Link entries with [[Entry title]] while writing and they'll appear here as a map of your thinking."),
            ("New-entry shortcut from any app (⌥⌘J)", "New-entry shortcut from any app (⌥⌘J)"),
            ("Entry text, attachments, and automatic backups (AES-256-GCM; the key lives in your Keychain).",
             "Entry text, attachments, and automatic backups (AES-256-GCM; the key lives in your Keychain)."),
            ("Quick notes are saved as normal entries tagged #quick.", "Quick notes are saved as normal entries tagged #quick."),
            ("Day One: choose Export → JSON in Day One. Apple Journal: in Journal choose File › Export.",
             "Day One: choose Export → JSON in Day One. Apple Journal: in Journal choose File › Export."),
            ("Filters \(String(count))", "Filters 3"),
            ("\(String(count)) memories across \(String(years)) \(years == 1 ? "year" : "years")",
             "3 memories across 2 years"),
            ("\(String(1_500)) pt", "1500 pt"),
            ("100% local", "100% local"),
            ("\(String(count)) at 100%", "3 at 100%"),
        ]
        for (copy, english) in literals {
            #expect(Pixels.text(copy.text) == Pixels.text(Text(verbatim: english)), "\(english)")
        }
    }

    @Test("why call sites interpolate String(n): a key groups an Int, a String does not")
    func intInterpolationTrap() {
        let width = 1_500
        #expect(Pixels.text(CopyText("\(width) pt").text) != Pixels.text(Text(verbatim: "1500 pt")))
        #expect(Pixels.text(CopyText("\(String(width)) pt").text) == Pixels.text(Text(verbatim: "1500 pt")))
    }
}
