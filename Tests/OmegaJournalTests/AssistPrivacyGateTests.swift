import Foundation
import Testing
import OmegaJournalCore
@testable import OmegaJournal

/// `W2EditAssistPrivacy.mayUse` is the one hidden-entry rule; the gate in
/// front of the model applies it, and callers pass the lock state explicitly.
@Suite("Assist privacy: one hidden-entry rule")
struct AssistPrivacyGateTests {
    @Test("truth table: hidden text reaches assist only while unlocked AND opted in",
          arguments: [false, true], [false, true])
    func truthTable(unlocked: Bool, optedIn: Bool) throws {
        let allowed = W2EditAssistPrivacy.allowsHidden(unlocked: unlocked, optedIn: optedIn)
        #expect(allowed == (unlocked && optedIn))
        for isHidden in [false, true] {
            let rule = W2EditAssistPrivacy.mayUse(isHidden: isHidden, unlocked: unlocked, optedIn: optedIn)
            #expect(rule == (!isHidden || (unlocked && optedIn)))
            #expect(W2EditAssistPrivacy.mayUse(isHidden: isHidden, hiddenAllowed: allowed) == rule)
            // The gate agrees with the rule.
            var refused = false
            do {
                try SmartAssist.gate(body: "some words", isHidden: isHidden, enabled: true, hiddenAllowed: allowed)
            } catch SmartAssistError.hiddenEntry {
                refused = true
            }
            #expect(refused == !rule)
        }
    }

    @Test("hiddenAllowed needs the caller's lock state and the opt-in")
    func explicitUnlock() {
        TestSharedEnvironment.pin()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("oj-assist-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let db = DatabaseManager(databasePath: root.appendingPathComponent("j.sqlite3").path,
                                 attachmentsPath: root.appendingPathComponent("a").path)
        #expect(!SmartAssist.hiddenAllowed(db, unlocked: true))     // not opted in
        db.setBool(W2EditAssistPrivacy.includeHiddenKey, true)
        #expect(!SmartAssist.hiddenAllowed(db, unlocked: false))    // opted in, locked
        #expect(SmartAssist.hiddenAllowed(db, unlocked: true))
    }
}
