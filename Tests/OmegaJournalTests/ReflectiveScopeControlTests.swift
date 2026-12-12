import Foundation
import Testing
@testable import OmegaJournal

/// One auth-gated scope rule for Calendar and Insights.
@Suite("Reflective scope control")
@MainActor
struct ReflectiveScopeControlTests {
    @Test("the toggle changes the scope only while authenticated")
    func toggleNeedsAuthentication() {
        typealias C = ReflectiveScopeControl
        #expect(C.visibility(afterToggle: true, isAuthenticated: true, current: .visibleOnly) == .includePrivate)
        #expect(C.visibility(afterToggle: false, isAuthenticated: true, current: .includePrivate) == .visibleOnly)
        // A toggle that races a lock is refused, in both directions.
        #expect(C.visibility(afterToggle: true, isAuthenticated: false, current: .visibleOnly) == .visibleOnly)
        #expect(C.visibility(afterToggle: false, isAuthenticated: false, current: .includePrivate) == .includePrivate)
    }

    @Test("Calendar and Insights both build the shared control (no private copies of the rule)")
    func oneCopyOfTheRule() throws {
        for file in ["Calendar/CalendarView.swift", "Insights/InsightsWorkspaceView.swift"] {
            let text = try RepoFiles.read("Sources/OmegaJournal/Views/\(file)")
            #expect(text.contains("ReflectiveScopeControl("), "\(file)")
            #expect(!text.contains("ReflectionScopeBar("), "\(file) builds the bar directly")
            #expect(!text.contains("analyticsVisibility = includePrivate"), "\(file) sets the scope itself")
        }
    }
}
