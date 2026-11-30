import Foundation
import SwiftUI
import TipKit
import OmegaJournalCore

// MARK: - TipKit (three tips, each once, behind "Show tips")
//
// - Command palette: shown on the Journal list toolbar until ⌘K is used.
// - Hidden entries: shown on the Hidden sidebar row until it is opened.
// - Ask Your Journal: shown on Today when on-device help is available.
// Tips never appear in the test runner (no datastore is configured there)
// and never while App Lock or a launch gate covers the window, because the
// tip views only exist inside the unlocked journal UI.

struct W2ShellCommandPaletteTip: Tip {
    var id: String { W2ShellTipsPolicy.tipIDs[0] }
    var title: Text { Text("Jump anywhere with ⌘K") }
    var message: Text? { Text("Open the command palette to find entries, switch views and run commands.") }
    var image: Image? { Image(systemName: "command") }
    var options: [any TipOption] { [Tips.MaxDisplayCount(W2ShellTipsPolicy.maxDisplayCount)] }
}

struct W2ShellHiddenEntriesTip: Tip {
    var id: String { W2ShellTipsPolicy.tipIDs[1] }
    var title: Text { Text("Hidden entries stay locked") }
    var message: Text? { Text("Hide an entry from its menu. Opening Hidden asks for Touch ID or your password.") }
    var image: Image? { Image(systemName: "eye.slash") }
    var options: [any TipOption] { [Tips.MaxDisplayCount(W2ShellTipsPolicy.maxDisplayCount)] }
}

struct W2ShellAskJournalTip: Tip {
    var id: String { W2ShellTipsPolicy.tipIDs[2] }
    var title: Text { Text("Ask your journal") }
    var message: Text? { Text("Ask a question about past entries. Answers are made on this Mac (⌥⌘A).") }
    var image: Image? { Image(systemName: "sparkles") }
    var options: [any TipOption] { [Tips.MaxDisplayCount(W2ShellTipsPolicy.maxDisplayCount)] }
}

@MainActor
enum W2ShellTips {
    private(set) static var isConfigured = false

    static var showTips: Bool {
        W2ShellTipsPolicy.showsTips(storedValue: UserDefaults.standard.object(forKey: W2ShellTipsPolicy.showTipsKey))
    }

    /// Called once at launch. No-op in the test runner and unbundled builds.
    static func configureIfAppropriate() {
        guard !isConfigured,
              W2ShellTipsPolicy.shouldConfigure(isTestRunner: BiometricAuth.isTestRunnerProcess,
                                                bundleIdentifier: Bundle.main.bundleIdentifier) else { return }
        do {
            // One tip a day at most, so the three never pile up together.
            try Tips.configure([.displayFrequency(.daily)])
            isConfigured = true
            if !showTips { Tips.hideAllTipsForTesting() }
        } catch {
            // TipKit is a nicety; failing to configure it changes nothing else.
        }
    }

    /// The "Show tips" switch. Turning tips back on resets them so each shows once more.
    static func setShowTips(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: W2ShellTipsPolicy.showTipsKey)
        guard isConfigured else { return }
        if on {
            try? Tips.resetDatastore()
            isConfigured = false
            configureIfAppropriate()
        } else {
            Tips.hideAllTipsForTesting()
        }
    }

    static func commandPaletteUsed() {
        guard isConfigured else { return }
        W2ShellCommandPaletteTip().invalidate(reason: .actionPerformed)
    }
    static func hiddenEntriesOpened() {
        guard isConfigured else { return }
        W2ShellHiddenEntriesTip().invalidate(reason: .actionPerformed)
    }
    static func askJournalUsed() {
        guard isConfigured else { return }
        W2ShellAskJournalTip().invalidate(reason: .actionPerformed)
    }
}

extension View {
    /// Attaches a tip as a popover, only when TipKit is configured and the
    /// person has not turned tips off.
    @ViewBuilder
    func w2ShellTip(_ tip: some Tip, arrowEdge: Edge = .top) -> some View {
        if W2ShellTips.isConfigured && W2ShellTips.showTips {
            popoverTip(tip, arrowEdge: arrowEdge)
        } else {
            self
        }
    }
}

/// The "Show tips" switch for Settings ▸ General (wired by the settings owner).
struct W2ShellShowTipsToggle: View {
    @State private var on = W2ShellTips.showTips

    var body: some View {
        Toggle("Show tips", isOn: $on)
            .onChange(of: on) { _, value in W2ShellTips.setShowTips(value) }
            .help("Short hints about the command palette, hidden entries and Ask Your Journal. Each shows once.")
    }
}
